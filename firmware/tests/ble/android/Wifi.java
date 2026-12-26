package org.xuanhui.bleprobe;

import android.content.Context;
import android.net.ConnectivityManager;
import android.net.LinkProperties;
import android.net.Network;
import android.net.NetworkCapabilities;
import android.net.RouteInfo;
import android.os.SystemClock;

import org.json.JSONException;
import org.json.JSONObject;

import java.io.BufferedInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.Proxy;
import java.net.Socket;

import static java.nio.charset.StandardCharsets.US_ASCII;
import static java.nio.charset.StandardCharsets.UTF_8;

/** Board test API only. Never send credentials via the phone's default route. */
final class Wifi {
    @SuppressWarnings("deprecation") // One fresh snapshot per request, including offline setup Wi-Fi.
    private static Network onLink(Context context, InetAddress ip) throws IOException {
        ConnectivityManager cm = context.getSystemService(ConnectivityManager.class);
        Network selected = null;
        for (Network network : cm.getAllNetworks()) {
            NetworkCapabilities caps = cm.getNetworkCapabilities(network);
            LinkProperties link = cm.getLinkProperties(network);
            if (caps == null || link == null || !caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)
                    || !caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)) continue;
            for (RouteInfo route : link.getRoutes()) {
                if (route.hasGateway() || route.getDestination().getPrefixLength() == 0
                        || !route.getDestination().contains(ip)) continue;
                if (selected != null && !selected.equals(network)) throw new IOException("wifi_ambiguous");
                selected = network;
            }
        }
        if (selected == null) throw new IOException("no_direct_wifi_route");
        return selected;
    }

    static JSONObject request(Context context, JSONObject command) throws IOException, JSONException {
        String host = command.getString("ip");
        String path = command.getString("path");
        String token = command.optString("token", "");
        if (!host.matches("([0-9]{1,3}\\.){3}[0-9]{1,3}")
                || !path.matches("/api/(status|setup|login|logout|light|ble|homekit|pd)")
                || !(token.isEmpty() || token.matches("[0-9a-f]{48}"))) throw new IOException("bad_http");
        byte[] octets = new byte[4];
        String[] fields = host.split("\\.");
        for (int i = 0; i < 4; ++i) octets[i] = (byte) Integer.parseInt(fields[i]);
        InetAddress ip = InetAddress.getByAddress(octets);
        if (!ip.isSiteLocalAddress() || !host.equals(ip.getHostAddress())) throw new IOException("bad_ip");
        Network network = onLink(context, ip);
        byte[] body = command.has("body") ? command.getJSONObject("body").toString().getBytes(UTF_8) : null;
        if (body != null && !path.matches("/api/(setup|login|logout|light|ble)")) throw new IOException("bad_post");
        // One direct request. No redirects, retries, proxy, DNS or cookies.
        try (Socket socket = new Socket(Proxy.NO_PROXY)) {
            network.bindSocket(socket);
            socket.connect(new InetSocketAddress(ip, 80), 3000);
            socket.setSoTimeout(9000);
            String headers = (body == null ? "GET " : "POST ") + path + " HTTP/1.1\r\nHost: " + host
                    + "\r\nConnection: close\r\nX-XH-Language: en\r\n"
                    + (token.isEmpty() ? "" : "X-XH-Session: " + token + "\r\n")
                    + (body == null ? "" : "X-XH-Request: 1\r\nContent-Type: application/json\r\n"
                            + "Content-Length: " + body.length + "\r\n") + "\r\n";
            socket.getOutputStream().write(headers.getBytes(US_ASCII));
            if (body != null) socket.getOutputStream().write(body);
            JSONObject result = response(new BufferedInputStream(socket.getInputStream()));
            if ("/api/homekit".equals(path) && result.getInt("status") == 200) {
                // Keep HomeKit setup material off the USB channel.
                JSONObject state = new JSONObject(result.getString("text"));
                String[] metrics = {"free_heap", "min_heap", "largest"};
                result.put("text", new JSONObject(state, metrics).toString());
            }
            return result;
        } catch (IOException ignored) {
            throw new IOException("http_exchange");
        }
    }

    // ESP HTTPD sends a bounded, uncompressed response with Content-Length.
    private static JSONObject response(InputStream in) throws IOException, JSONException {
        long deadline = SystemClock.elapsedRealtime() + 10_000;
        String status = line(in, deadline);
        if (!status.matches("HTTP/1\\.[01] [1-5][0-9]{2}( .*)?")) throw new IOException();
        int code = Integer.parseInt(status.substring(9, 12));
        int length = -1;
        for (int count = 0; ; ++count) {
            if (count == 40) throw new IOException();
            String header = line(in, deadline);
            if (header.isEmpty()) break;
            int colon = header.indexOf(':');
            if (colon <= 0) throw new IOException();
            String key = header.substring(0, colon);
            if (key.equalsIgnoreCase("Transfer-Encoding")) throw new IOException();
            if (key.equalsIgnoreCase("Content-Length")) {
                String value = header.substring(colon + 1).trim();
                if (length != -1 || !value.matches("[0-9]{1,5}")) throw new IOException();
                length = Integer.parseInt(value);
            }
        }
        if (length < 0 || length > 16384) throw new IOException();
        byte[] data = new byte[length];
        for (int offset = 0; offset < length;) {
            if (SystemClock.elapsedRealtime() >= deadline) throw new IOException();
            int n = in.read(data, offset, length - offset);
            if (n < 0) throw new IOException();
            offset += n;
        }
        return new JSONObject().put("status", code).put("text", new String(data, UTF_8));
    }

    private static String line(InputStream in, long deadline) throws IOException {
        StringBuilder line = new StringBuilder();
        while (line.length() < 1024 && SystemClock.elapsedRealtime() < deadline) {
            int c = in.read();
            if (c == '\r' && in.read() == '\n') return line.toString();
            if (c < 32 || c > 126) throw new IOException();
            line.append((char) c);
        }
        throw new IOException();
    }
}
