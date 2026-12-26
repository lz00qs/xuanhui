package org.xuanhui.bleprobe;

import android.Manifest;
import android.app.Activity;
import android.content.pm.PackageManager;
import android.net.LocalServerSocket;
import android.net.LocalSocket;
import android.os.Bundle;
import android.view.WindowManager;
import android.widget.TextView;
import android.window.OnBackInvokedDispatcher;

import org.json.JSONException;
import org.json.JSONObject;

import java.io.DataInputStream;
import java.io.DataOutputStream;
import java.io.File;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.StandardCopyOption;
import java.util.Base64;
import java.util.UUID;

import static java.nio.charset.StandardCharsets.UTF_8;

/** A single USB ADB driver owns the link for the lifetime of its local socket. */
public final class MainActivity extends Activity {
    private LocalServerSocket server;
    private volatile LocalSocket peer;
    private Thread worker;
    private Central central;
    private final String token = UUID.randomUUID().toString();

    @Override public void onCreate(Bundle saved) {
        super.onCreate(saved);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        getOnBackInvokedDispatcher().registerOnBackInvokedCallback(
                OnBackInvokedDispatcher.PRIORITY_DEFAULT, this::finishAndRemoveTask);
        TextView help = new TextView(this);
        help.setTextSize(18);
        help.setPadding(40, 60, 40, 60);
        setContentView(help);
        try {
            String name = "xh-ble-" + UUID.randomUUID();
            server = new LocalServerSocket(name);
            // No command, address, HTTP body or notification is persisted.
            File staging = new File(getFilesDir(), "endpoint.tmp");
            Files.write(staging.toPath(), (name + " " + token).getBytes(UTF_8));
            Files.move(staging.toPath(), new File(getFilesDir(), "endpoint").toPath(),
                    StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE);
            worker = new Thread(this::serve, "xh-ble-probe");
            worker.start();
            help.setText("玄晖 BLE 测试\n\nUSB 调试已就绪。探针仅连接已绑定设备。\n\n首次使用请先在本机通过玄晖 App 完成按键配对，断开 App 连接并保留系统绑定。\n\n按返回键退出测试。");
            if (checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) != PackageManager.PERMISSION_GRANTED)
                requestPermissions(new String[]{Manifest.permission.BLUETOOTH_CONNECT}, 1);
        } catch (IOException ignored) {
            help.setText("USB 测试服务未启动，请重新打开探针。");
        }
    }

    private void serve() {
        while (!Thread.currentThread().isInterrupted()) {
            try (LocalSocket socket = server.accept()) {
                peer = socket;
                if (Thread.currentThread().isInterrupted()) break;
                // ADB on a retail Android phone runs as shell.
                if (socket.getPeerCredentials().getUid() != 2000) continue;
                socket.setSoTimeout(4000);
                DataInputStream input = new DataInputStream(socket.getInputStream());
                DataOutputStream output = new DataOutputStream(socket.getOutputStream());
                if (!token.equals(receive(input, 4096).getString("token"))) continue;
                send(output, new JSONObject().put("ready", true));
                socket.setSoTimeout(0);
                while (!Thread.currentThread().isInterrupted()) {
                    JSONObject cmd = receive(input, 22 * 1024); // One Base64-encoded 16 KiB OTA batch.
                    JSONObject response;
                    try {
                        response = run(cmd);
                    } catch (IOException | SecurityException | IllegalArgumentException | IllegalStateException
                            | JSONException failed) {
                        // Only internal labels may cross the channel. Never echo malformed requests.
                        String reason = failed.getMessage();
                        if (!(failed instanceof IOException) || reason == null || !reason.matches("[a-z_0-9]{1,64}"))
                            reason = "probe_request_failed";
                        response = new JSONObject().put("failure", reason);
                    }
                    send(output, response);
                }
            } catch (InterruptedException stopped) {
                break;
            } catch (IOException | JSONException closed) {
                if (Thread.currentThread().isInterrupted()) break;
            } finally {
                peer = null;
                release();
            }
        }
    }

    private static JSONObject receive(DataInputStream input, int limit) throws IOException, JSONException {
        int size = input.readInt();
        if (size < 2 || size > limit) throw new IOException();
        byte[] bytes = new byte[size];
        input.readFully(bytes);
        JSONObject cmd = new JSONObject(new String(bytes, UTF_8));
        if (size > 4096 && !"ota_data".equals(cmd.optString("op"))) throw new IOException();
        return cmd;
    }

    private static void send(DataOutputStream output, JSONObject answer) throws IOException {
        byte[] bytes = answer.toString().getBytes(UTF_8);
        output.writeInt(bytes.length);
        output.write(bytes);
        output.flush();
    }

    private JSONObject run(JSONObject cmd) throws IOException, JSONException, InterruptedException {
        JSONObject result = new JSONObject();
        String op = cmd.getString("op");
        if ("http".equals(op)) return Wifi.request(this, cmd);
        if ("open".equals(op)) {
            if (central != null) throw new IOException("already_open");
            if (cmd.optBoolean("pair")) throw new IOException("pair_in_app");
            Central link = new Central();
            try {
                result.put("state", link.open(this, cmd.getString("address")));
                central = link;
            } finally {
                if (central == null) link.close();
            }
        } else if ("close".equals(op)) {
            try { if (central != null) central.disconnect(); }
            finally { release(); }
        } else {
            if (central == null) throw new IOException("not_open");
            switch (op) {
                case "read": result.put("state", central.read()); break;
                case "write": central.write(cmd.getString("value")); break;
                case "poll": result.put("notifications", central.poll()); break;
                case "ota_mtu": result.put("mtu", central.otaMtu()); break;
                case "ota_status": result.put("value", central.otaStatus()); break;
                case "ota_command": central.otaCommand(Base64.getDecoder().decode(cmd.getString("value"))); break;
                case "ota_data":
                    central.otaData(cmd.getLong("offset"), Base64.getDecoder().decode(cmd.getString("value")));
                    break;
                default: throw new IOException("unknown_op");
            }
        }
        return result;
    }

    private void release() {
        if (central != null) central.close();
        central = null;
    }

    @Override protected void onDestroy() {
        if (worker != null) worker.interrupt();
        try { if (server != null) server.close(); } catch (IOException ignored) { }
        LocalSocket active = peer;
        try { if (active != null) active.close(); } catch (IOException ignored) { }
        super.onDestroy();
    }
}
