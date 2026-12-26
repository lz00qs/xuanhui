package org.xuanhui.bleprobe;

import android.bluetooth.BluetoothAdapter;
import android.bluetooth.BluetoothDevice;
import android.bluetooth.BluetoothGatt;
import android.bluetooth.BluetoothGattCallback;
import android.bluetooth.BluetoothGattCharacteristic;
import android.bluetooth.BluetoothGattDescriptor;
import android.bluetooth.BluetoothGattService;
import android.bluetooth.BluetoothManager;
import android.bluetooth.BluetoothProfile;
import android.bluetooth.BluetoothStatusCodes;
import android.content.Context;
import android.os.Build;
import android.os.SystemClock;

import org.json.JSONArray;

import java.io.IOException;
import java.util.Arrays;
import java.util.UUID;
import java.util.concurrent.ArrayBlockingQueue;
import java.util.concurrent.TimeUnit;

import static java.nio.charset.StandardCharsets.US_ASCII;

/** One instance per link. Only the probe worker invokes GATT operations. */
final class Central extends BluetoothGattCallback implements AutoCloseable {
    private static final UUID SERVICE = UUID.fromString("45e70101-a18b-4c70-b0c3-719a2211550f");
    private static final UUID ID = UUID.fromString("45e70102-a18b-4c70-b0c3-719a2211550f");
    private static final UUID CONTROL = UUID.fromString("45e70103-a18b-4c70-b0c3-719a2211550f");
    private static final UUID STATE = UUID.fromString("45e70104-a18b-4c70-b0c3-719a2211550f");
    private static final UUID OTA_CONTROL = UUID.fromString("45e70105-a18b-4c70-b0c3-719a2211550f");
    private static final UUID OTA_DATA = UUID.fromString("45e70106-a18b-4c70-b0c3-719a2211550f");
    private static final UUID PAIRING = UUID.fromString("45e70109-a18b-4c70-b0c3-719a2211550f");
    private static final UUID CCCD = UUID.fromString("00002902-0000-1000-8000-00805f9b34fb");

    private static final class Reply {
        final String op;
        final int status;
        final byte[] value;

        Reply(String op, int status, byte[] value) {
            this.op = op;
            this.status = status;
            this.value = value;
        }
    }

    private final ArrayBlockingQueue<Reply> replies = new ArrayBlockingQueue<>(8);
    private final ArrayBlockingQueue<String> notifications = new ArrayBlockingQueue<>(256);
    private volatile boolean disconnected, overflow, servicesChanged, mtuRequested;
    private volatile int mtu = 23;
    private boolean invalid;
    private BluetoothGatt gatt;
    private BluetoothGattCharacteristic state, control, otaControl, otaData;

    private void reply(String op, int status, byte[] value) {
        if (!replies.offer(new Reply(op, status, value))) overflow = true;
    }

    @Override public void onConnectionStateChange(BluetoothGatt remote, int status, int next) {
        if (next == BluetoothProfile.STATE_CONNECTED && status == BluetoothGatt.GATT_SUCCESS) {
            reply("connect", status, null);
        } else if (next == BluetoothProfile.STATE_DISCONNECTED || status != BluetoothGatt.GATT_SUCCESS) {
            disconnected = true;
            reply("disconnect", status, null);
        }
    }

    @Override public void onServicesDiscovered(BluetoothGatt remote, int status) {
        reply("services", status, null);
    }

    @Override public void onServiceChanged(BluetoothGatt remote) {
        servicesChanged = true;
    }

    @Override public void onMtuChanged(BluetoothGatt remote, int size, int status) {
        if (status == BluetoothGatt.GATT_SUCCESS) mtu = size;
        // Android can also announce an MTU change without an outstanding request.
        if (mtuRequested) {
            mtuRequested = false;
            reply("mtu", status, null);
        }
    }

    @Override public void onCharacteristicRead(BluetoothGatt remote, BluetoothGattCharacteristic c,
            byte[] value, int status) {
        if (ID.equals(c.getUuid())) reply("identity", status, value);
        if (PAIRING.equals(c.getUuid())) reply("bond", status, value);
        if (STATE.equals(c.getUuid())) reply("read", status, value);
        if (OTA_CONTROL.equals(c.getUuid())) reply("ota_status", status, value);
    }

    @Override public void onCharacteristicWrite(BluetoothGatt remote, BluetoothGattCharacteristic c, int status) {
        if (CONTROL.equals(c.getUuid())) reply("write", status, null);
        if (OTA_CONTROL.equals(c.getUuid())) reply("ota_command", status, null);
        if (OTA_DATA.equals(c.getUuid())) reply("ota_data", status, null);
    }

    @Override public void onDescriptorWrite(BluetoothGatt remote, BluetoothGattDescriptor d, int status) {
        if (CCCD.equals(d.getUuid()) && STATE.equals(d.getCharacteristic().getUuid()))
            reply("subscribe", status, null);
    }

    @Override public void onCharacteristicChanged(BluetoothGatt remote, BluetoothGattCharacteristic c,
            byte[] value) {
        if (STATE.equals(c.getUuid()) && !notifications.offer(hex(value))) overflow = true;
    }

    private byte[] await(String op, int seconds) throws IOException, InterruptedException {
        Reply result = replies.poll(seconds, TimeUnit.SECONDS);
        // A late callback can no longer be correlated with a later command.
        if (result == null || !op.equals(result.op)) invalid = true;
        if (result == null) throw new IOException(op + "_timeout");
        if (!op.equals(result.op) || result.status != BluetoothGatt.GATT_SUCCESS)
            throw new IOException(op + "_gatt_" + result.op + "_" + result.status);
        return result.value;
    }

    private void check() throws IOException {
        if (disconnected || gatt == null) throw new IOException("disconnected");
        if (invalid) throw new IOException("link_indeterminate");
        if (servicesChanged) throw new IOException("service_changed_reconnect");
        if (overflow) throw new IOException("callback_overflow");
    }

    private static void requireBond(BluetoothDevice device) throws IOException {
        if (device.getBondState() != BluetoothDevice.BOND_BONDED) throw new IOException("not_bonded");
    }

    String open(Context context, String address) throws IOException, InterruptedException {
        if (!BluetoothAdapter.checkBluetoothAddress(address)) throw new IOException("bad_address");
        BluetoothAdapter adapter = context.getSystemService(BluetoothManager.class).getAdapter();
        if (adapter == null || !adapter.isEnabled()) throw new IOException("bluetooth_disabled");
        BluetoothDevice device = adapter.getRemoteLeDevice(address, BluetoothDevice.ADDRESS_TYPE_PUBLIC);
        if (!address.equals(device.getAddress())) throw new IOException("wrong_peer");
        requireBond(device);
        gatt = device.connectGatt(context, false, this, BluetoothDevice.TRANSPORT_LE);
        check();
        await("connect", 15);
        BluetoothDevice peer = gatt.getDevice();
        if (!address.equals(peer.getAddress()) || (Build.VERSION.SDK_INT >= 35
                && peer.getAddressType() != BluetoothDevice.ADDRESS_TYPE_PUBLIC)) throw new IOException("wrong_peer");
        // Cached discovery can complete before a bonded link restores encryption.
        Thread.sleep(800);
        requireBond(device);
        // A bonded link can invalidate Android's cached handles as it encrypts.
        for (int attempt = 0; attempt < 2; ++attempt) {
            servicesChanged = false;
            if (!gatt.discoverServices()) throw new IOException("discover_request");
            await("services", 15);
            if (!servicesChanged) break;
        }
        check();
        BluetoothGattService service = gatt.getService(SERVICE);
        if (service == null || service.getType() != BluetoothGattService.SERVICE_TYPE_PRIMARY)
            throw new IOException("service_missing");
        BluetoothGattCharacteristic id = service.getCharacteristic(ID);
        control = service.getCharacteristic(CONTROL);
        state = service.getCharacteristic(STATE);
        otaControl = service.getCharacteristic(OTA_CONTROL);
        otaData = service.getCharacteristic(OTA_DATA);
        BluetoothGattDescriptor cccd = state == null ? null : state.getDescriptor(CCCD);
        if (cccd == null || id == null || control == null || !gatt.readCharacteristic(id))
            throw new IOException("identity_request");
        if (!Arrays.equals("XH-HUB-01/1".getBytes(US_ASCII), await("identity", 15)))
            throw new IOException("wrong_identity");
        checkBond(device, service.getCharacteristic(PAIRING));
        String baseline = read();
        if (!gatt.setCharacteristicNotification(state, true)
                || gatt.writeDescriptor(cccd, BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE)
                        != BluetoothStatusCodes.SUCCESS) throw new IOException("subscribe_request");
        await("subscribe", 10);
        check();
        return baseline;
    }

    // 09 is read-only for this probe. Older firmware only has the Android bond check.
    private void checkBond(BluetoothDevice device, BluetoothGattCharacteristic pairing)
            throws IOException, InterruptedException {
        long until = SystemClock.elapsedRealtime() + 15_000;
        while (true) {
            check();
            requireBond(device);
            if (pairing == null) return;
            if (!gatt.readCharacteristic(pairing)) throw new IOException("bond_read_request");
            byte[] status = await("bond", 5);
            if (status == null || status.length != 1) throw new IOException("bad_bond_state");
            if (status[0] == 4) return;
            if (status[0] != 6) throw new IOException("not_bonded");
            if (SystemClock.elapsedRealtime() >= until) throw new IOException("bond_restore_timeout");
            Thread.sleep(500);
        }
    }

    String read() throws IOException, InterruptedException {
        check();
        if (!gatt.readCharacteristic(state)) throw new IOException("read_request");
        return hex(await("read", 12));
    }

    void write(String value) throws IOException, InterruptedException {
        check();
        if (!value.matches("[0-9a-f]{8}")) throw new IOException("bad_control");
        byte[] bytes = new byte[4];
        for (int i = 0; i < bytes.length; ++i)
            bytes[i] = (byte) Integer.parseInt(value.substring(i * 2, i * 2 + 2), 16);
        if (gatt.writeCharacteristic(control, bytes, BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT)
                != BluetoothStatusCodes.SUCCESS) throw new IOException("write_request");
        await("write", 10);
    }

    private void checkOta() throws IOException {
        check();
        int write = BluetoothGattCharacteristic.PROPERTY_WRITE;
        int both = write | BluetoothGattCharacteristic.PROPERTY_READ;
        if (otaControl == null || otaData == null || (otaControl.getProperties() & both) != both
                || (otaData.getProperties() & write) == 0)
            throw new IOException("ota_service_missing_or_cached");
    }

    int otaMtu() throws IOException, InterruptedException {
        checkOta();
        mtuRequested = true;
        try {
            if (!gatt.requestMtu(247)) throw new IOException("ota_mtu_request");
            await("mtu", 15);
        } finally {
            mtuRequested = false;
        }
        checkOta();
        if (mtu < OtaFrames.MIN_MTU || mtu > 517) throw new IOException("ota_mtu_" + mtu);
        if (!gatt.requestConnectionPriority(BluetoothGatt.CONNECTION_PRIORITY_HIGH))
            throw new IOException("ota_priority_request");
        return mtu;
    }

    String otaStatus() throws IOException, InterruptedException {
        checkOta();
        if (!gatt.readCharacteristic(otaControl)) throw new IOException("ota_status_request");
        return hex(await("ota_status", 15));
    }

    private void otaWrite(BluetoothGattCharacteristic c, byte[] value, String op)
            throws IOException, InterruptedException {
        checkOta();
        if (value.length == 0 || value.length > mtu - 3) throw new IOException("ota_bad_length");
        if (gatt.writeCharacteristic(c, value, BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT)
                != BluetoothStatusCodes.SUCCESS) throw new IOException(op + "_request");
        // A reboot after the acknowledgement is valid. A disconnect before it is not an ACK.
        await(op, 25);
    }

    void otaCommand(byte[] value) throws IOException, InterruptedException {
        otaWrite(otaControl, value, "ota_command");
    }

    void otaData(long offset, byte[] value) throws IOException, InterruptedException {
        OtaFrames.send(mtu, offset, value, frame -> otaWrite(otaData, frame, "ota_data"));
    }

    JSONArray poll() throws IOException {
        check();
        JSONArray result = new JSONArray();
        String value;
        while ((value = notifications.poll()) != null) result.put(value);
        check();
        return result;
    }

    void disconnect() throws IOException, InterruptedException {
        if (gatt == null || disconnected) return;
        gatt.disconnect();
        await("disconnect", 6);
    }

    @Override public void close() {
        if (gatt != null) {
            try { if (!disconnected) gatt.disconnect(); }
            finally { gatt.close(); }
        }
    }

    private static String hex(byte[] value) {
        String digits = "0123456789abcdef";
        StringBuilder result = new StringBuilder(2 * value.length);
        for (byte b : value) result.append(digits.charAt((b & 255) >>> 4)).append(digits.charAt(b & 15));
        return result.toString();
    }
}
