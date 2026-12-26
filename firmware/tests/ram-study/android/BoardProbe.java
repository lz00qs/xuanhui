package org.xuanhui.labprobe;

import android.content.Context;
import android.net.ConnectivityManager;
import android.net.LinkProperties;
import android.net.Network;
import android.net.NetworkCapabilities;
import android.net.NetworkRequest;
import android.net.RouteInfo;
import android.net.wifi.WifiInfo;
import android.os.Handler;
import android.os.SystemClock;

import org.json.JSONObject;

import java.io.BufferedInputStream;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.net.Inet4Address;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.Proxy;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;
import java.util.HashMap;
import java.util.Map;
import java.util.Objects;
import java.util.regex.Pattern;

import static org.xuanhui.labprobe.ProbeFiles.bool;
import static org.xuanhui.labprobe.ProbeFiles.text;

/** Pinned HTTP on a single Android Wi-Fi Network, never the default network. */
final class BoardProbe {
    private static final Pattern HOTSPOT = Pattern.compile("XuanHui-[0-9A-F]{4}");
    private static final Pattern HOSTNAME = Pattern.compile("xuanhui-hub-[0-9a-f]{4}\\.local");
    private static final Pattern BOOT = Pattern.compile("[0-9a-f]{16}");
    private static final Pattern IMAGE = Pattern.compile("[0-9a-f]{64}");
    private static final Pattern VERSION = Pattern.compile("[A-Za-z0-9.+_-]{1,32}");
    private static final Pattern TOKEN = Pattern.compile("[0-9a-f]{48}");
    // Exact error returned by this pinned firmware with X-XH-Language: en.
    private static final String CONNECT_FAILED =
            "Could not connect. Check the Wi-Fi password, signal strength and router settings.";
    private static final int MAX_BODY = 8192;
    private static final int CONNECT_MS = 750;
    private static final int READ_MS = 1000;
    private static final int REPLY_MS = 2000;
    private static final int PASSWORD_REPLY_MS = 8000;
    private static final Inet4Address AP = privateIp("192.168.4.1");

    private final ConnectivityManager connectivity;
    private final Handler main;
    private final Map<Network, Link> networks = new HashMap<>();
    private ConnectivityManager.NetworkCallback callback;
    private Socket activeSocket;
    private boolean stopped;

    BoardProbe(Context context, Handler main) {
        this.connectivity = context.getSystemService(ConnectivityManager.class);
        this.main = main;
    }

    // Run on the main thread with precise location permission. WiFiInfo obtained
    // via getNetworkCapabilities() is redacted even when the app has permission.
    synchronized void trackWifi() {
        if (stopped || callback != null) return;
        ConnectivityManager.NetworkCallback observer = new ConnectivityManager.NetworkCallback(
                ConnectivityManager.NetworkCallback.FLAG_INCLUDE_LOCATION_INFO) {
            @Override public void onCapabilitiesChanged(Network network, NetworkCapabilities caps) {
                synchronized (BoardProbe.this) {
                    if (callback != this) return;
                    Link link = networks.computeIfAbsent(network, unused -> new Link());
                    link.wifi = caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)
                            && !caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)
                            && caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)
                            && caps.getTransportInfo() instanceof WifiInfo
                            ? (WifiInfo) caps.getTransportInfo() : null;
                }
            }

            @Override public void onLinkPropertiesChanged(Network network, LinkProperties properties) {
                synchronized (BoardProbe.this) {
                    if (callback == this) {
                        networks.computeIfAbsent(network, unused -> new Link()).properties = properties;
                    }
                }
            }

            @Override public void onLost(Network network) {
                synchronized (BoardProbe.this) {
                    if (callback == this) networks.remove(network);
                }
            }
        };
        NetworkRequest request = new NetworkRequest.Builder()
                .addTransportType(NetworkCapabilities.TRANSPORT_WIFI).build();
        connectivity.registerNetworkCallback(request, observer, main);
        callback = observer;
    }

    // Android can redact SSIDs while the operator is in Settings. Request a
    // fresh snapshot after the user returns to the activity.
    synchronized void refreshWifi() {
        if (callback == null) return;
        untrackWifi();
        trackWifi();
    }

    private void untrackWifi() {
        if (callback != null) connectivity.unregisterNetworkCallback(callback);
        callback = null;
        networks.clear();
    }

    synchronized void cancelIo() {
        if (activeSocket != null) {
            try { activeSocket.close(); } catch (IOException ignored) { }
        }
    }

    synchronized void destroy() {
        stopped = true;
        cancelIo();
        untrackWifi();
    }

    private static final class Link {
        WifiInfo wifi;
        LinkProperties properties;
    }

    private static final class Binding {
        final Network network;
        final String ssid, bssid;

        Binding(Network network, WifiInfo wifi) {
            this.network = network;
            this.ssid = ssid(wifi);
            this.bssid = wifi.getBSSID();
        }

        boolean matches(Binding other) {
            return other != null && network.equals(other.network) && ssid.equals(other.ssid)
                    && Objects.equals(bssid, other.bssid);
        }
    }

    private synchronized Binding select(Inet4Address destination, String name, boolean setup)
            throws ProbeFiles.Failure {
        Binding match = null;
        LinkProperties properties = null;
        for (Map.Entry<Network, Link> entry : networks.entrySet()) {
            Link link = entry.getValue();
            if (link.wifi == null) continue;
            String observed = ssid(link.wifi);
            if (observed.isEmpty() || (name != null && !name.equals(observed))) continue;
            if (setup && (!HOTSPOT.matcher(observed).matches()
                    || link.wifi.getCurrentSecurityType() != WifiInfo.SECURITY_TYPE_OPEN)) continue;
            if (match != null) throw new ProbeFiles.Failure("wifi_ambiguous");
            match = new Binding(entry.getKey(), link.wifi);
            properties = link.properties;
        }
        if (properties == null || properties.getLinkAddresses().stream()
                .anyMatch(addr -> destination.equals(addr.getAddress()))) return null;
        // A default route or gateway is insufficient. Stay on the selected LAN.
        for (RouteInfo route : properties.getRoutes()) {
            if (!route.hasGateway() && route.getDestination().getPrefixLength() > 0
                    && route.getDestination().contains(destination)) return match;
        }
        return null;
    }

    private static String ssid(WifiInfo wifi) {
        String name = wifi.getSSID();
        if (name == null || name.length() < 2) return "";
        // WifiInfo returns UTF-8 SSIDs quoted; unknown/non-UTF-8 cannot match.
        if (name.charAt(0) != '"' || name.charAt(name.length() - 1) != '"') return "";
        return name.substring(1, name.length() - 1);
    }

    static Inet4Address privateIp(String ip) {
        if (ip == null || ip.length() > 15) return null;
        String[] parts = ip.split("\\.", -1);
        if (parts.length != 4) return null;
        byte[] value = new byte[4];
        for (int i = 0; i < 4; ++i) {
            String part = parts[i];
            if (!part.matches("0|[1-9][0-9]{0,2}")) return null;
            int octet = Integer.parseInt(part);
            if (octet > 255) return null;
            value[i] = (byte) octet;
        }
        int a = value[0] & 255, b = value[1] & 255;
        if (!(a == 10 || (a == 172 && b >= 16 && b <= 31) || (a == 192 && b == 168))) return null;
        try { return (Inet4Address) InetAddress.getByAddress(value); }
        catch (IOException impossible) { throw new AssertionError(); }
    }

    static final class Setup {
        final String image, version, slot, hotspot, target, hostname;
        final boolean afterConnectionFailure;

        Setup(ProbeFiles.Command cmd) throws ProbeFiles.Failure {
            boolean attach = cmd.op.equals("lan_attach");
            if (!(attach ? cmd.hasOnly("image", "version", "slot", "target", "hostname", "ip")
                    : cmd.hasOnly("image", "version", "slot", "hotspot", "target", "after_connection_failure"))) {
                throw new ProbeFiles.Failure("bad_command");
            }
            try {
                image = text(cmd.fields, "image");
                version = text(cmd.fields, "version");
                slot = text(cmd.fields, "slot");
                hotspot = cmd.fields.containsKey("hotspot") ? text(cmd.fields, "hotspot") : null;
                target = cmd.fields.containsKey("target") ? text(cmd.fields, "target") : null;
                hostname = attach ? text(cmd.fields, "hostname") : null;
                afterConnectionFailure = cmd.fields.containsKey("after_connection_failure")
                        && bool(cmd.fields, "after_connection_failure");
            } catch (IOException ignored) {
                throw new ProbeFiles.Failure("bad_command");
            }
            if (!IMAGE.matcher(image).matches() || !VERSION.matcher(version).matches()
                    || !(slot.equals("ota_0") || slot.equals("ota_1"))
                    || (hotspot != null && !HOTSPOT.matcher(hotspot).matches())
                    || (target != null && !validSsid(target))
                    || (attach && (target == null || !HOSTNAME.matcher(hostname).matches()))
                    || (afterConnectionFailure && (hotspot == null || target == null || hotspot.equals(target)))) {
                throw new ProbeFiles.Failure("bad_command");
            }
        }
    }

    static boolean validSsid(String value) {
        return value != null && !value.isEmpty() && value.indexOf('\0') < 0
                && value.indexOf('\r') < 0 && value.indexOf('\n') < 0
                && StandardCharsets.UTF_8.newEncoder().canEncode(value)
                && value.getBytes(StandardCharsets.UTF_8).length <= 32;
    }

    static final class Pin {
        final Setup setup;
        final Binding ap;
        final String boot, hostname;

        Pin(Setup setup, Binding ap, Status status) {
            this.setup = setup;
            this.ap = ap;
            this.boot = status.boot;
            this.hostname = status.hostname;
        }

        boolean permitsTarget(String ssid) {
            return ap != null && !ssid.equals(ap.ssid) && (setup.target == null || ssid.equals(setup.target));
        }
    }

    Pin preflight(Setup setup) throws ProbeFiles.Failure, InterruptedException {
        long until = SystemClock.elapsedRealtime() + 70_000;
        do {
            Binding ap = select(AP, setup.hotspot, true);
            if (ap != null) {
                Reply reply = getStatus(ap, AP, null);
                if (reply.http != 0 && reply.http != 200) throw new ProbeFiles.Failure("ap_http");
                if (reply.http == 200) {
                    Status status = status(reply, "ap_identity");
                    if (!status.matches(setup, null)) throw new ProbeFiles.Failure("ap_identity");
                    if (!status.idleFirstSetup(setup)) throw new ProbeFiles.Failure("ap_not_empty");
                    return new Pin(setup, ap, status);
                }
            }
            Thread.sleep(350);
        } while (SystemClock.elapsedRealtime() < until);
        throw new ProbeFiles.Failure("ap_unavailable");
    }

    ProbeFiles.Answer submitSetup(Pin pin, String ssid, char[] wifi, char[] admin)
            throws ProbeFiles.Failure, InterruptedException {
        if (!validSsid(ssid) || !pin.permitsTarget(ssid)) throw new ProbeFiles.Failure("bad_input");
        int http;
        try {
            Binding current = select(AP, pin.ap.ssid, true);
            if (!pin.ap.matches(current)) throw new ProbeFiles.Failure("ap_recheck");
            Status before = status(getStatus(current, AP, null), "ap_recheck");
            if (!before.matches(pin.setup, pin) || !before.idleFirstSetup(pin.setup)
                    || !pin.ap.matches(select(AP, pin.ap.ssid, true))) {
                throw new ProbeFiles.Failure("ap_recheck");
            }
            // One POST. No retry, redirect, cookie, DNS, or fallback routing.
            byte[] body = new JSONObject(Map.of("ssid", ssid, "wifi", new String(wifi),
                    "admin", new String(admin))).toString().getBytes(StandardCharsets.UTF_8);
            try { http = exchange(current, AP, "/api/setup", body, null, false).http; }
            finally { Arrays.fill(body, (byte) 0); }
        } finally {
            Arrays.fill(wifi, '\0');
        }
        if (http != 200 && http != 0) return setupAnswer("setup_http", pin, http);

        // The AP may drop as soon as the station commits. Try to catch the
        // address/error, but never wait for the AP to come back after loss.
        long until = SystemClock.elapsedRealtime() + 22_000;
        boolean missed = false;
        boolean observedConnecting = false;
        while (SystemClock.elapsedRealtime() < until) {
            Binding ap;
            try { ap = select(AP, pin.ap.ssid, true); }
            catch (ProbeFiles.Failure ignored) { return setupAnswer("setup_status_mismatch", pin, http); }
            if (!pin.ap.matches(ap)) break;
            Reply reply = getStatus(ap, AP, null);
            if (reply.http == 0) {
                if (missed) break;
                missed = true; // AP/STA may briefly switch channel together.
                Thread.sleep(350);
                continue;
            }
            if (reply.http != 200) return setupAnswer("setup_status_mismatch", pin, http);
            missed = false;
            Status after;
            try { after = status(reply, "setup_status_mismatch"); }
            catch (ProbeFiles.Failure ignored) { return setupAnswer("setup_status_mismatch", pin, http); }
            if (!after.matches(pin.setup, pin) || after.recovery || after.authenticated) {
                return setupAnswer("setup_status_mismatch", pin, http);
            }
            if (!after.error.isEmpty()) {
                // A missing HTTP status and the unchanged prior failure do not
                // prove this request was accepted or that it failed again.
                if (http == 0 && !observedConnecting && after.idleFirstSetup(pin.setup)) {
                    Thread.sleep(350);
                    continue;
                }
                return setupAnswer("setup_network_error", pin, http);
            }
            if (after.configured && !after.connecting) {
                if (!ssid.equals(after.ssid)) return setupAnswer("setup_status_mismatch", pin, http);
                ProbeFiles.Answer result = setupAnswer(null, pin, http);
                if (privateIp(after.ip) != null && !AP.getHostAddress().equals(after.ip)) {
                    result.put("ip", after.ip);
                }
                return result;
            }
            // On ambiguous transport, check an observable in-progress commit;
            // otherwise there is no evidence to wait for on the still-idle AP.
            if (http == 0 && !after.connecting) break;
            observedConnecting |= after.connecting;
            Thread.sleep(350);
        }
        return setupAnswer(null, pin, http);
    }

    private static ProbeFiles.Answer setupAnswer(String reason, Pin pin, int http) {
        return new ProbeFiles.Answer(reason).put("boot", pin.boot).put("http", http);
    }

    Pin attachLan(Setup expected, Inet4Address ip) throws ProbeFiles.Failure, InterruptedException {
        if (expected.hostname == null || AP.equals(ip)) throw new ProbeFiles.Failure("bad_command");
        long until = SystemClock.elapsedRealtime() + 22_000;
        do {
            Binding link = select(ip, expected.target, false);
            if (link != null) {
                Reply reply = getStatus(link, ip, null);
                if (reply.http != 0 && reply.http != 200) throw new ProbeFiles.Failure("lan_http");
                if (reply.http == 200) {
                    Status status = status(reply, "lan_identity");
                    Pin pin = new Pin(expected, null, status);
                    if (!status.matchesLan(pin, expected.target, ip, false)
                            || !link.matches(select(ip, expected.target, false))) {
                        throw new ProbeFiles.Failure("lan_identity");
                    }
                    return pin;
                }
            }
            Thread.sleep(350);
        } while (SystemClock.elapsedRealtime() < until);
        throw new ProbeFiles.Failure("lan_unavailable");
    }

    ProbeFiles.Answer lan(Pin pin, String ssid, char[] admin, Inet4Address ip, boolean login)
            throws ProbeFiles.Failure, InterruptedException {
        long until = SystemClock.elapsedRealtime() + (login ? 65_000 : 12_000);
        do {
            Binding link = select(ip, ssid, false);
            if (link != null) {
                Reply reply = getStatus(link, ip, null);
                if (reply.http != 0 && reply.http != 200) throw new ProbeFiles.Failure("lan_http");
                if (reply.http == 200) {
                    Status status = status(reply, "lan_identity");
                    if (!status.matchesLan(pin, ssid, ip, false)) {
                        throw new ProbeFiles.Failure("lan_identity");
                    }
                    ProbeFiles.Answer answer = ProbeFiles.Answer.ok().put("boot", pin.boot).put("http", 200);
                    if (login) {
                        ProbeFiles.Answer failure = authenticate(link, pin, ssid, admin, ip);
                        if (failure != null) return failure.put("anonymous_status_verified", true);
                        answer.put("authenticated", true).put("logout_confirmed", true);
                    }
                    return answer;
                }
            }
            Thread.sleep(350);
        } while (SystemClock.elapsedRealtime() < until);
        throw new ProbeFiles.Failure("lan_unavailable");
    }

    private ProbeFiles.Answer authenticate(Binding link, Pin pin, String ssid, char[] admin, Inet4Address ip)
            throws ProbeFiles.Failure {
        if (!link.matches(select(ip, ssid, false))) throw new ProbeFiles.Failure("lan_changed");
        byte[] body = new JSONObject(Map.of("password", new String(admin)))
                .toString().getBytes(StandardCharsets.UTF_8);
        Reply login;
        try { login = exchange(link, ip, "/api/login", body, null, true, PASSWORD_REPLY_MS); }
        finally { Arrays.fill(body, (byte) 0); }
        if (login.http != 200) return ProbeFiles.Answer.fail("auth_login_http").put("http", login.http);

        String token;
        try { token = text(ProbeFiles.object(login.body), "token"); }
        catch (IOException ignored) { throw new ProbeFiles.Failure("auth_token"); }
        finally { Arrays.fill(login.body, (byte) 0); }
        if (!TOKEN.matcher(token).matches()) throw new ProbeFiles.Failure("auth_token");
        boolean loggedOut = false;
        try {
            if (!link.matches(select(ip, ssid, false))) throw new ProbeFiles.Failure("lan_changed");
            Status status = status(getStatus(link, ip, token), "auth_status");
            if (!status.matchesLan(pin, ssid, ip, true)) throw new ProbeFiles.Failure("auth_status");
        } finally {
            // Revoke even if the authenticated proof fails, but only on this link.
            if (link.matches(select(ip, ssid, false))) {
                loggedOut = exchange(link, ip, "/api/logout", new byte[0], token, false).http == 200;
            }
        }
        if (!loggedOut) throw new ProbeFiles.Failure("auth_logout_http");
        return null;
    }

    private static final class Status {
        final String project, model, image, version, slot, boot, hostname, ip, ssid;
        final String error;
        final boolean configured, connecting, recovery, authenticated;

        Status(Map<String, Object> fields) throws IOException {
            project = text(fields, "project");
            model = text(fields, "model");
            image = text(fields, "image");
            version = text(fields, "version");
            slot = text(fields, "slot");
            boot = text(fields, "boot");
            hostname = text(fields, "hostname");
            ip = text(fields, "ip");
            ssid = text(fields, "ssid");
            configured = bool(fields, "configured");
            connecting = bool(fields, "connecting");
            recovery = bool(fields, "recovery_ap");
            authenticated = bool(fields, "authenticated");
            error = text(fields, "error");
        }

        boolean matches(Setup setup, Pin pin) {
            return project.equals("xuanhui-ble-lab") && model.equals("XH-HUB-01")
                    && image.equals(setup.image) && version.equals(setup.version) && slot.equals(setup.slot)
                    && BOOT.matcher(boot).matches() && HOSTNAME.matcher(hostname).matches()
                    && (setup.hostname == null || setup.hostname.equals(hostname))
                    && (pin == null || (boot.equals(pin.boot) && hostname.equals(pin.hostname)));
        }

        boolean idleFirstSetup(Setup setup) {
            return !configured && !connecting && !recovery && !authenticated && ip.isEmpty() && ssid.isEmpty()
                    && error.equals(setup.afterConnectionFailure ? CONNECT_FAILED : "");
        }

        boolean matchesLan(Pin pin, String expectSsid, Inet4Address expectIp, boolean auth) {
            return matches(pin.setup, pin) && configured && !connecting && !recovery && error.isEmpty()
                    && authenticated == auth && expectSsid.equals(ssid) && expectIp.getHostAddress().equals(ip);
        }
    }

    private static Status status(Reply reply, String reason) throws ProbeFiles.Failure {
        try {
            if (reply.http != 200) throw new IOException();
            return new Status(ProbeFiles.object(reply.body));
        } catch (IOException ignored) {
            throw new ProbeFiles.Failure(reason);
        } finally {
            Arrays.fill(reply.body, (byte) 0);
        }
    }

    private Reply getStatus(Binding link, Inet4Address ip, String token) {
        return exchange(link, ip, "/api/status", null, token, true);
    }

    private static final class Reply {
        int http;
        byte[] body = new byte[0];
    }

    private synchronized void trackSocket(Socket socket) throws IOException {
        if (stopped || Thread.currentThread().isInterrupted()) throw new IOException();
        activeSocket = socket;
    }

    private synchronized void forgetSocket(Socket socket) {
        if (activeSocket == socket) activeSocket = null;
    }

    private Reply exchange(Binding link, Inet4Address ip, String path, byte[] body, String token,
            boolean readJson) {
        return exchange(link, ip, path, body, token, readJson, REPLY_MS);
    }

    private Reply exchange(Binding link, Inet4Address ip, String path, byte[] body, String token,
            boolean readJson, int replyMs) {
        Reply reply = new Reply();
        // ESP HTTPD sends Content-Length for these routes. A fresh direct socket
        // avoids HTTP client retries of a POST if the AP tears down mid-request.
        try (Socket socket = new Socket(Proxy.NO_PROXY)) {
            trackSocket(socket);
            try {
                link.network.bindSocket(socket);
                socket.connect(new InetSocketAddress(ip, 80), CONNECT_MS);
                socket.setSoTimeout(replyMs == REPLY_MS ? READ_MS : replyMs);
                String headers = (body == null ? "GET " : "POST ") + path
                         + " HTTP/1.1\r\nHost: " + ip.getHostAddress() + "\r\nConnection: close\r\n"
                         + "Cache-Control: no-store\r\nAccept-Encoding: identity\r\nX-XH-Language: en\r\n"
                        + (body == null ? "" : "X-XH-Request: 1\r\nContent-Type: application/json\r\n"
                                + "Content-Length: " + body.length + "\r\n")
                        + (token == null ? "" : "X-XH-Session: " + token + "\r\n") + "\r\n";
                byte[] headerBytes = headers.getBytes(StandardCharsets.US_ASCII);
                byte[] packet = body == null ? headerBytes : Arrays.copyOf(headerBytes, headerBytes.length + body.length);
                if (body != null) System.arraycopy(body, 0, packet, headerBytes.length, body.length);
                try {
                    if (Thread.currentThread().isInterrupted()) throw new IOException();
                    socket.getOutputStream().write(packet);
                } finally {
                    Arrays.fill(headerBytes, (byte) 0);
                    Arrays.fill(packet, (byte) 0);
                }

                long deadline = SystemClock.elapsedRealtime() + replyMs;
                InputStream input = new BufferedInputStream(socket.getInputStream());
                String first = line(input, deadline);
                if (!first.matches("HTTP/1\\.[01] [1-5][0-9]{2}( .*)?")) throw new IOException();
                reply.http = Integer.parseInt(first.substring(9, 12));
                if (!readJson || reply.http != 200) return reply;

                int length = -1;
                int remaining = 4096;
                while (true) {
                    String field = line(input, deadline);
                    remaining -= field.length() + 2;
                    if (remaining < 0) throw new IOException();
                    if (field.isEmpty()) break;
                    int colon = field.indexOf(':');
                    if (colon <= 0) throw new IOException();
                    String name = field.substring(0, colon);
                    if (name.equalsIgnoreCase("Transfer-Encoding")) throw new IOException();
                    if (name.equalsIgnoreCase("Content-Length")) {
                        String size = field.substring(colon + 1).trim();
                        if (length != -1 || !size.matches("[0-9]{1,5}")) throw new IOException();
                        length = Integer.parseInt(size);
                    }
                }
                if (length < 2 || length > MAX_BODY) throw new IOException();
                byte[] bytes = new byte[length];
                int count = 0;
                try {
                    while (count < length) {
                        if (SystemClock.elapsedRealtime() >= deadline) throw new IOException();
                        int n = input.read(bytes, count, length - count);
                        if (n < 0) throw new IOException();
                        count += n;
                    }
                    reply.body = bytes;
                } finally {
                    if (reply.body != bytes) Arrays.fill(bytes, (byte) 0);
                }
            } finally {
                forgetSocket(socket);
            }
        } catch (IOException | SecurityException ignored) {
            // Preserve a known status line. Only no status at all means HTTP 0.
        }
        return reply;
    }

    private static String line(InputStream input, long deadline) throws IOException {
        ByteArrayOutputStream bytes = new ByteArrayOutputStream();
        while (bytes.size() < 1024 && SystemClock.elapsedRealtime() < deadline) {
            int value = input.read();
            if (value < 0) throw new IOException();
            if (value == '\r') {
                if (input.read() != '\n') throw new IOException();
                return bytes.toString(StandardCharsets.US_ASCII.name());
            }
            if (value < 32 || value >= 127) throw new IOException();
            bytes.write(value);
        }
        throw new IOException();
    }
}
