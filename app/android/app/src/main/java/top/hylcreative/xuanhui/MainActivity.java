package top.hylcreative.xuanhui;

import android.net.ConnectivityManager;
import android.net.LinkProperties;
import android.net.Network;
import android.net.NetworkCapabilities;
import android.net.NetworkRequest;
import android.net.wifi.WifiManager;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.provider.Settings;
import android.view.WindowManager;

import java.util.ArrayList;

import io.flutter.embedding.android.FlutterActivity;
import io.flutter.embedding.engine.FlutterEngine;
import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import io.flutter.plugin.common.StandardMethodCodec;

public final class MainActivity extends FlutterActivity {
    private MethodChannel credentials;
    private MethodChannel panel;
    private WifiManager.MulticastLock multicast;
    private LanDiscovery discovery;
    private final Handler main = new Handler(Looper.getMainLooper());
    private final ArrayList<ConnectivityManager.NetworkCallback> networkCallbacks = new ArrayList<>(2);
    private final Runnable networkChanged = () -> {
        if (panel != null) panel.invokeMethod("networkChanged", null);
    };

    @Override public void configureFlutterEngine(FlutterEngine engine) {
        super.configureFlutterEngine(engine);
        BinaryMessenger messenger = engine.getDartExecutor().getBinaryMessenger();
        credentials = new MethodChannel(messenger, "top.hylcreative.xuanhui/credentials",
                StandardMethodCodec.INSTANCE, messenger.makeBackgroundTaskQueue());
        credentials.setMethodCallHandler(new Credentials(getApplicationContext()));
        panel = new MethodChannel(messenger, "top.hylcreative.xuanhui/panel");
        panel.setMethodCallHandler(this::handlePanel);
        ConnectivityManager manager = getSystemService(ConnectivityManager.class);
        if (manager != null && networkCallbacks.isEmpty()) {
            watchNetwork(manager, null);
            // A lamp's local-only Wi-Fi can coexist with a cellular default route.
            watchNetwork(manager, new NetworkRequest.Builder()
                    .addTransportType(NetworkCapabilities.TRANSPORT_WIFI).build());
        }
    }

    private void watchNetwork(ConnectivityManager manager, NetworkRequest request) {
        ConnectivityManager.NetworkCallback callback = new ConnectivityManager.NetworkCallback() {
            private void changed() {
                if (!networkCallbacks.contains(this)) return;
                main.removeCallbacks(networkChanged);
                main.postDelayed(networkChanged, 500);
            }

            @Override public void onAvailable(Network network) { changed(); }
            @Override public void onLinkPropertiesChanged(Network network, LinkProperties properties) {
                changed();
            }
        };
        try {
            if (request == null) manager.registerDefaultNetworkCallback(callback, main);
            else manager.registerNetworkCallback(request, callback, main);
            networkCallbacks.add(callback);
        } catch (RuntimeException unavailable) {
            // Network monitoring is optional. Manual refresh still works.
        }
    }

    private void stopWatchingNetworks() {
        ConnectivityManager manager = getSystemService(ConnectivityManager.class);
        if (manager != null) {
            for (ConnectivityManager.NetworkCallback callback : networkCallbacks) {
                try {
                    manager.unregisterNetworkCallback(callback);
                } catch (RuntimeException ignored) { /* Already unregistered. */ }
            }
        }
        networkCallbacks.clear();
        main.removeCallbacks(networkChanged);
    }

    private void handlePanel(MethodCall call, MethodChannel.Result result) {
        if ("clientName".equals(call.method)) {
            String name = null;
            try {
                name = Settings.Global.getString(getContentResolver(), Settings.Global.DEVICE_NAME);
            } catch (RuntimeException unavailable) {
                // Some devices restrict access to the user-defined name.
            }
            if (name == null || name.trim().isEmpty()) {
                name = Build.UNKNOWN.equals(Build.MODEL) ? null : Build.MODEL;
            }
            result.success(name);
            return;
        }
        if ("discoverLan".equals(call.method)) {
            if (discovery != null) discovery.finish();
            discovery = new LanDiscovery(getApplicationContext(), result);
            discovery.start();
            return;
        }
        if (!(call.arguments instanceof Boolean)) {
            result.notImplemented();
            return;
        }
        boolean enabled = (Boolean) call.arguments;
        switch (call.method) {
            case "keepScreenOn":
                if (enabled) getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
                else getWindow().clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
                break;
            case "setMulticastEnabled":
                try {
                    setMulticastEnabled(enabled);
                } catch (RuntimeException unavailable) {
                    result.error("multicast", "Wi-Fi multicast unavailable", null);
                    return;
                }
                break;
            default:
                result.notImplemented();
                return;
        }
        result.success(null);
    }

    private void setMulticastEnabled(boolean enabled) {
        if (enabled && multicast == null) {
            WifiManager wifi = getApplicationContext().getSystemService(WifiManager.class);
            if (wifi == null) throw new IllegalStateException();
            multicast = wifi.createMulticastLock("XuanHui:mDNS");
            multicast.setReferenceCounted(false);
        }
        if (multicast == null || multicast.isHeld() == enabled) return;
        if (enabled) multicast.acquire();
        else multicast.release();
    }

    @Override public void cleanUpFlutterEngine(FlutterEngine engine) {
        stopWatchingNetworks();
        if (panel != null) panel.setMethodCallHandler(null);
        panel = null;
        if (credentials != null) credentials.setMethodCallHandler(null);
        if (discovery != null) discovery.finish();
        discovery = null;
        setMulticastEnabled(false);
        getWindow().clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        super.cleanUpFlutterEngine(engine);
    }
}
