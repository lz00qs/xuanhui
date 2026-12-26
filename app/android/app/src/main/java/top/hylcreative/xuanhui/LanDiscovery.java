package top.hylcreative.xuanhui;

import android.content.Context;
import android.net.nsd.NsdManager;
import android.net.nsd.NsdServiceInfo;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;

import java.net.Inet4Address;
import java.net.InetAddress;
import java.nio.charset.StandardCharsets;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.HashSet;
import java.util.List;
import java.util.Map;

import io.flutter.plugin.common.MethodChannel;

/** One bounded scan. Keep all state on the main thread, including NSD callbacks. */
final class LanDiscovery implements NsdManager.DiscoveryListener {
    private static final byte[] MODEL = "XH-HUB-01".getBytes(StandardCharsets.US_ASCII);
    private final Handler main = new Handler(Looper.getMainLooper());
    private final NsdManager nsd;
    private final ArrayDeque<NsdServiceInfo> pending = new ArrayDeque<>();
    private final HashSet<String> seen = new HashSet<>();
    private final List<Map<String, Object>> found = new ArrayList<>();
    private MethodChannel.Result result;
    private boolean resolving;

    LanDiscovery(Context context, MethodChannel.Result result) {
        nsd = context.getSystemService(NsdManager.class);
        this.result = result;
    }

    void start() {
        if (nsd == null) {
            finish();
            return;
        }
        main.postDelayed(this::finish, 3000);
        try {
            nsd.discoverServices("_http._tcp.", NsdManager.PROTOCOL_DNS_SD, this);
        } catch (RuntimeException unavailable) {
            finish();
        }
    }

    @Override public void onServiceFound(NsdServiceInfo info) {
        main.post(() -> {
            String name = info.getServiceName();
            if (result == null || name == null || !seen.add(name)) return;
            if (name.startsWith("玄晖 ") || name.startsWith("XuanHui ")) pending.addFirst(info);
            else pending.addLast(info);
            resolveNext();
        });
    }

    // Older Android NSD allows only one in-flight resolution.
    @SuppressWarnings("deprecation")
    private void resolveNext() {
        if (resolving || result == null || pending.isEmpty()) return;
        resolving = true;
        try {
            nsd.resolveService(pending.remove(), resolver);
        } catch (RuntimeException unavailable) {
            finish();
        }
    }

    private final NsdManager.ResolveListener resolver = new NsdManager.ResolveListener() {
        @Override public void onServiceResolved(NsdServiceInfo info) {
            main.post(() -> resolved(info));
        }

        @Override public void onResolveFailed(NsdServiceInfo info, int error) {
            main.post(() -> resolved(null));
        }
    };

    @SuppressWarnings("deprecation")
    private void resolved(NsdServiceInfo info) {
        if (result == null) return;
        resolving = false;
        if (info != null && info.getServiceName() != null
                && Arrays.equals(MODEL, info.getAttributes().get("model"))
                && info.getPort() > 0 && info.getPort() <= 65535) {
            List<InetAddress> addresses = Build.VERSION.SDK_INT >= 34
                    ? info.getHostAddresses() : Collections.singletonList(info.getHost());
            for (InetAddress ip : addresses) {
                if (ip instanceof Inet4Address && !ip.isAnyLocalAddress()
                        && !ip.isLoopbackAddress() && !ip.isMulticastAddress()) {
                    found.add(Map.of("name", info.getServiceName(), "host", ip.getHostAddress(),
                            "port", info.getPort()));
                    break;
                }
            }
        }
        resolveNext();
    }

    void finish() {
        if (result == null) return;
        main.removeCallbacksAndMessages(null);
        pending.clear();
        if (nsd != null) {
            try {
                nsd.stopServiceDiscovery(this);
            } catch (RuntimeException ignored) { /* Already stopped. */ }
            if (resolving && Build.VERSION.SDK_INT >= 34) {
                try {
                    nsd.stopServiceResolution(resolver);
                } catch (RuntimeException ignored) { /* Already resolved. */ }
            }
        }
        result.success(found);
        result = null;
    }

    @Override public void onStartDiscoveryFailed(String type, int error) { main.post(this::finish); }
    @Override public void onDiscoveryStopped(String type) { main.post(this::finish); }
    @Override public void onDiscoveryStarted(String type) {}
    @Override public void onStopDiscoveryFailed(String type, int error) {}
    @Override public void onServiceLost(NsdServiceInfo info) {}
}
