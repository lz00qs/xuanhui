package org.xuanhui.labprobe;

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
import android.bluetooth.le.BluetoothLeScanner;
import android.bluetooth.le.ScanCallback;
import android.bluetooth.le.ScanRecord;
import android.bluetooth.le.ScanResult;
import android.bluetooth.le.ScanSettings;
import android.content.Context;
import android.os.Handler;
import android.os.ParcelUuid;
import android.os.SystemClock;

import org.json.JSONArray;

import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.UUID;

/** An Android BLE central that never writes a characteristic. Main-thread only. */
final class BleObserver {
    private static final String NAME = "XH-BLE-Lab";
    private static final byte[] IDENTITY = "XH-HUB-01 LAB".getBytes(StandardCharsets.US_ASCII);
    private static final UUID SERVICE = UUID.fromString("45e70001-a18b-4c70-b0c3-719a2211550f");
    private static final UUID PUBLIC_ID = UUID.fromString("45e70002-a18b-4c70-b0c3-719a2211550f");
    private static final UUID STATE = UUID.fromString("45e70004-a18b-4c70-b0c3-719a2211550f");
    private static final UUID CCCD = UUID.fromString("00002902-0000-1000-8000-00805f9b34fb");
    private static final ParcelUuid ADVERTISED_SERVICE = new ParcelUuid(SERVICE);
    private static final int MAX_SAMPLES = 64;
    private static final long BONDED_LINK_SETTLE_MS = 750;

    private enum Phase { IDLE, SCAN, CONNECT, DISCOVER, IDENTITY, STATE, BOND, CCCD, OPEN, LOST, CLOSING }

    interface OpenResult { void done(ProbeFiles.Answer answer); }

    private final Context context;
    private final Handler main;
    private final Map<BluetoothDevice, Evidence> seen = new HashMap<>();
    private final List<String> notifications = new ArrayList<>();
    private final List<Long> received = new ArrayList<>();
    private final Runnable bondPoll = this::waitForBond;
    private Phase phase = Phase.IDLE;
    private BluetoothLeScanner scanner;
    private ScanCallback scanCallback;
    private BluetoothDevice device;
    private BluetoothGatt gatt;
    private BluetoothGattCharacteristic publicId, state;
    private BluetoothGattDescriptor cccd;
    private Runnable deadline;
    private OpenResult opening, closing;
    private long openUntil, connectedAt;
    private String pinnedAddress, baseline, notificationFailure;
    private boolean bondRetried, subscribed;

    BleObserver(Context context, Handler main) {
        this.context = context;
        this.main = main;
    }

    void open(String pinnedPeer, OpenResult completion) {
        if (phase != Phase.IDLE && phase != Phase.LOST) {
            completion.done(ProbeFiles.Answer.fail("ble_already_open"));
            return;
        }
        reset();
        pinnedAddress = pinnedPeer;
        opening = completion;
        openUntil = SystemClock.elapsedRealtime() + 95_000;
        try {
            BluetoothManager manager = context.getSystemService(BluetoothManager.class);
            BluetoothAdapter adapter = manager == null ? null : manager.getAdapter();
            if (adapter == null || !adapter.isEnabled()
                    || (scanner = adapter.getBluetoothLeScanner()) == null) {
                failOpen("ble_disabled");
                return;
            }
            phase = Phase.SCAN;
            scanCallback = new ScanCallback() {
                @Override public void onScanResult(int callbackType, ScanResult result) {
                    if (this == scanCallback) observe(result);
                }

                @Override public void onBatchScanResults(List<ScanResult> results) {
                    if (this == scanCallback) for (ScanResult result : results) observe(result);
                }

                @Override public void onScanFailed(int errorCode) {
                    if (this == scanCallback) failOpen("ble_scan_failed");
                }
            };
            // The name is in the scan response, the service UUID in the advert.
            // A UUID filter can hide evidence needed to disambiguate devices.
            scanner.startScan(null, new ScanSettings.Builder().setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY)
                    .setReportDelay(0).build(), scanCallback);
            timer(5_500, this::selectDevice);
        } catch (SecurityException | IllegalStateException ignored) {
            failOpen("ble_scan_failed");
        }
    }

    private static final class Evidence {
        boolean name, service, connectable;
    }

    private void observe(ScanResult result) {
        if (phase != Phase.SCAN || result == null) return;
        ScanRecord advert = result.getScanRecord();
        if (advert == null) return;
        String name = advert.getDeviceName();
        List<ParcelUuid> services = advert.getServiceUuids();
        boolean service = services != null && services.contains(ADVERTISED_SERVICE);
        BluetoothDevice remote = result.getDevice();
        if (remote == null) return;
        Evidence evidence = seen.get(remote);
        if (evidence == null) {
            if (!NAME.equals(name) && !service) return;
            if (seen.size() >= 64) { failOpen("ble_scan_ambiguous"); return; }
            evidence = new Evidence();
            seen.put(remote, evidence);
        }
        if (name != null) evidence.name = NAME.equals(name);
        evidence.service |= service;
        evidence.connectable |= result.isConnectable();
    }

    private void selectDevice() {
        stopScan();
        boolean connectable = false;
        for (Map.Entry<BluetoothDevice, Evidence> entry : seen.entrySet()) {
            Evidence evidence = entry.getValue();
            if (!evidence.name || !evidence.service) continue;
            if (device != null) { failOpen("ble_scan_ambiguous"); return; }
            device = entry.getKey();
            connectable = evidence.connectable;
        }
        seen.clear();
        if (device == null) { failOpen("ble_not_found"); return; }
        if (!connectable) { failOpen("ble_not_connectable"); return; }
        try {
            if (pinnedAddress != null) {
                if (!pinnedAddress.equals(device.getAddress())) {
                    failOpen("ble_fixture_peer");
                    return;
                }
                if (device.getAddressType() != BluetoothDevice.ADDRESS_TYPE_PUBLIC) {
                    failOpen("ble_fixture_address_type");
                    return;
                }
                if (device.getBondState() != BluetoothDevice.BOND_BONDED) {
                    failOpen("ble_fixture_not_bonded");
                    return;
                }
            }
            phase = Phase.CONNECT;
            gatt = device.connectGatt(context, false, callbacks, BluetoothDevice.TRANSPORT_LE,
                    BluetoothDevice.PHY_LE_1M_MASK, main);
            if (gatt == null) { failOpen("ble_connect"); return; }
        } catch (SecurityException | IllegalArgumentException ignored) {
            failOpen("ble_connect");
            return;
        }
        stageTimeout(12_000, "ble_connect");
    }

    private final BluetoothGattCallback callbacks = new BluetoothGattCallback() {
        @Override public void onConnectionStateChange(BluetoothGatt remote, int status, int newState) {
            if (remote != gatt) return;
            if (newState == BluetoothProfile.STATE_DISCONNECTED || status != BluetoothGatt.GATT_SUCCESS) {
                if (phase == Phase.CLOSING) finishClose(newState == BluetoothProfile.STATE_DISCONNECTED
                        ? null : "ble_close");
                else if (phase == Phase.OPEN) { detach(); phase = Phase.LOST; }
                else failOpen(phase == Phase.CONNECT ? "ble_connect" : "ble_disconnected");
                return;
            }
            if (phase == Phase.CONNECT && newState == BluetoothProfile.STATE_CONNECTED) {
                connectedAt = SystemClock.elapsedRealtime();
                phase = Phase.DISCOVER;
                try {
                    if (!remote.discoverServices()) { failOpen("ble_discover"); return; }
                } catch (SecurityException ignored) { failOpen("ble_discover"); return; }
                stageTimeout(15_000, "ble_discover");
            }
        }

        @Override public void onServicesDiscovered(BluetoothGatt remote, int status) {
            if (remote != gatt || phase != Phase.DISCOVER) return;
            BluetoothGattService service = remote.getService(SERVICE);
            if (status != BluetoothGatt.GATT_SUCCESS || service == null
                    || service.getType() != BluetoothGattService.SERVICE_TYPE_PRIMARY) {
                failOpen("ble_service");
                return;
            }
            publicId = service.getCharacteristic(PUBLIC_ID);
            state = service.getCharacteristic(STATE);
            cccd = state == null ? null : state.getDescriptor(CCCD);
            if (!has(publicId, BluetoothGattCharacteristic.PROPERTY_READ)
                    || !has(state, BluetoothGattCharacteristic.PROPERTY_READ | BluetoothGattCharacteristic.PROPERTY_NOTIFY)
                    || cccd == null) {
                failOpen("ble_service");
                return;
            }
            phase = Phase.IDENTITY;
            // Cached discovery can finish almost immediately after reconnect.
            // In the pinned, already bonded run allow that link to settle before
            // sending its one public read; don't refresh caches or retry reads.
            long wait = pinnedAddress == null ? 0
                    : connectedAt + BONDED_LINK_SETTLE_MS - SystemClock.elapsedRealtime();
            if (wait > 0) timer(wait, BleObserver.this::readIdentity);
            else readIdentity();
        }

        @Override public void onCharacteristicRead(BluetoothGatt remote, BluetoothGattCharacteristic characteristic,
                byte[] value, int status) {
            if (remote != gatt) return;
            if (phase == Phase.IDENTITY && characteristic == publicId) {
                if (status != BluetoothGatt.GATT_SUCCESS) {
                    failOpen(status == BluetoothGatt.GATT_REQUEST_NOT_SUPPORTED
                            ? "ble_identity_gatt_request_not_supported" : "ble_identity_gatt_status");
                    return;
                }
                if (!Arrays.equals(value, IDENTITY)) { failOpen("ble_identity_value"); return; }
                readProtected();
            } else if (phase == Phase.STATE && characteristic == state) {
                if (status == BluetoothGatt.GATT_SUCCESS && validState(value)) {
                    baseline = hex(value);
                    subscribe();
                } else if (pinnedAddress == null && !bondRetried
                        && (status == BluetoothGatt.GATT_INSUFFICIENT_AUTHENTICATION
                        || status == BluetoothGatt.GATT_INSUFFICIENT_ENCRYPTION)) {
                    waitForSystemBond();
                } else {
                    failOpen("ble_protected_read");
                }
            }
        }

        @Override public void onDescriptorWrite(BluetoothGatt remote, BluetoothGattDescriptor descriptor, int status) {
            if (remote != gatt || phase != Phase.CCCD || descriptor != cccd) return;
            if (status != BluetoothGatt.GATT_SUCCESS || notificationFailure != null) {
                failOpen(notificationFailure == null ? "ble_subscribe" : notificationFailure);
                return;
            }
            cancelTimer();
            subscribed = true;
            phase = Phase.OPEN;
            OpenResult done = opening;
            opening = null;
            if (done != null) done.done(ProbeFiles.Answer.ok().put("state", baseline));
        }

        @Override public void onCharacteristicChanged(BluetoothGatt remote, BluetoothGattCharacteristic characteristic,
                byte[] value) {
            if (remote != gatt || characteristic != state || (phase != Phase.CCCD && phase != Phase.OPEN)
                    || notificationFailure != null) return;
            long now = SystemClock.elapsedRealtime();
            if (!validState(value)) notificationFailure = "ble_notify_malformed";
            else if (notifications.size() >= MAX_SAMPLES) notificationFailure = "ble_notify_overflow";
            else {
                notifications.add(hex(value));
                received.add(now);
            }
        }
    };

    private static boolean has(BluetoothGattCharacteristic characteristic, int properties) {
        return characteristic != null && (characteristic.getProperties() & properties) == properties;
    }

    private void read(BluetoothGattCharacteristic characteristic, long timeout, String request, String deadlineReason) {
        try {
            if (!gatt.readCharacteristic(characteristic)) { failOpen(request); return; }
        } catch (SecurityException ignored) { failOpen(request); return; }
        stageTimeout(timeout, deadlineReason);
    }

    private void readIdentity() {
        read(publicId, 20_000, "ble_identity_request", "ble_identity_timeout");
    }

    private void readProtected() {
        phase = Phase.STATE;
        read(state, bondRetried ? 12_000 : 45_000, "ble_protected_read", "ble_protected_read");
    }

    // Android normally handles the peripheral's security request or the
    // protected read itself. If it reports a security error, use normal OS
    // bonding and allow one protected read after bonding completes.
    private void waitForSystemBond() {
        phase = Phase.BOND;
        bondRetried = true;
        try {
            if (device.getBondState() == BluetoothDevice.BOND_NONE && !device.createBond()) {
                failOpen("ble_bond");
                return;
            }
        } catch (SecurityException ignored) { failOpen("ble_bond"); return; }
        stageTimeout(35_000, "ble_bond");
        main.postDelayed(bondPoll, 450);
    }

    private void waitForBond() {
        if (phase != Phase.BOND) return;
        try {
            if (device.getBondState() == BluetoothDevice.BOND_BONDED) { readProtected(); return; }
        } catch (SecurityException ignored) { failOpen("ble_bond"); return; }
        main.postDelayed(bondPoll, 450);
    }

    private void subscribe() {
        phase = Phase.CCCD;
        try {
            if (!gatt.setCharacteristicNotification(state, true)
                    || gatt.writeDescriptor(cccd, BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE)
                            != BluetoothStatusCodes.SUCCESS) {
                failOpen("ble_subscribe");
                return;
            }
        } catch (SecurityException | IllegalArgumentException ignored) {
            failOpen("ble_subscribe");
            return;
        }
        stageTimeout(12_000, "ble_subscribe");
    }

    ProbeFiles.Answer poll() {
        return new ProbeFiles.Answer(subscribed ? notificationFailure : "ble_not_open")
                .put("connected", isOpen())
                .put("notifications", new JSONArray(notifications))
                .put("received_ms", new JSONArray(received));
    }

    boolean isOpen() { return phase == Phase.OPEN; }

    void close(OpenResult completion) {
        opening = null;
        closing = completion;
        stopScan();
        cancelTimer();
        main.removeCallbacks(bondPoll);
        phase = Phase.CLOSING;
        if (gatt == null) { finishClose(null); return; }
        try { gatt.disconnect(); }
        catch (SecurityException ignored) { finishClose("ble_close"); return; }
        timer(3_000, () -> finishClose("ble_close_timeout"));
    }

    private void finishClose(String reason) {
        OpenResult done = closing;
        reset();
        if (done != null) done.done(new ProbeFiles.Answer(reason));
    }

    private void failOpen(String reason) {
        OpenResult done = opening;
        reset();
        if (done != null) done.done(ProbeFiles.Answer.fail(reason));
    }

    void reset() {
        opening = null;
        closing = null;
        cancelTimer();
        main.removeCallbacks(bondPoll);
        stopScan();
        detach();
        seen.clear();
        notifications.clear();
        received.clear();
        pinnedAddress = null;
        baseline = null;
        notificationFailure = null;
        bondRetried = false;
        subscribed = false;
        phase = Phase.IDLE;
    }

    private void detach() {
        BluetoothGatt link = gatt;
        gatt = null;
        state = publicId = null;
        cccd = null;
        device = null;
        if (link != null) {
            try { link.disconnect(); } catch (SecurityException ignored) { }
            try { link.close(); } catch (SecurityException ignored) { }
        }
    }

    private void stopScan() {
        BluetoothLeScanner active = scanner;
        ScanCallback callback = scanCallback;
        scanner = null;
        scanCallback = null;
        if (active != null && callback != null) {
            try { active.stopScan(callback); }
            catch (SecurityException | IllegalStateException ignored) { }
        }
    }

    private void stageTimeout(long limit, String reason) {
        timer(Math.min(limit, Math.max(0, openUntil - SystemClock.elapsedRealtime())), () -> failOpen(reason));
    }

    private void timer(long ms, Runnable task) {
        cancelTimer();
        deadline = task;
        main.postDelayed(task, ms);
    }

    private void cancelTimer() {
        if (deadline != null) main.removeCallbacks(deadline);
        deadline = null;
    }

    private static boolean validState(byte[] value) {
        return value != null && value.length == 7 && (value[0] & 255) <= 1
                && (value[1] & 255) >= 1 && (value[1] & 255) <= 100 && (value[2] & 255) <= 2;
    }

    private static String hex(byte[] value) {
        char[] output = new char[value.length * 2];
        String digits = "0123456789abcdef";
        for (int i = 0; i < value.length; i++) {
            output[2 * i] = digits.charAt((value[i] & 255) >>> 4);
            output[2 * i + 1] = digits.charAt(value[i] & 15);
        }
        return new String(output);
    }
}
