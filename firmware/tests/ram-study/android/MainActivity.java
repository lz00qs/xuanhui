package org.xuanhui.labprobe;

import android.Manifest;
import android.app.Activity;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.location.LocationManager;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.provider.Settings;
import android.text.InputFilter;
import android.text.InputType;
import android.text.TextUtils;
import android.view.ActionMode;
import android.view.Menu;
import android.view.MenuItem;
import android.view.View;
import android.view.WindowInsets;
import android.view.WindowManager;
import android.view.inputmethod.EditorInfo;
import android.view.inputmethod.InputMethodManager;
import android.view.textclassifier.TextClassifier;
import android.widget.Button;
import android.widget.CheckBox;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;

import java.io.IOException;
import java.net.Inet4Address;
import java.nio.ByteBuffer;
import java.nio.CharBuffer;
import java.nio.charset.CharacterCodingException;
import java.nio.charset.StandardCharsets;
import java.security.SecureRandom;
import java.util.Arrays;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.function.Consumer;

import org.xuanhui.labprobe.ProbeFiles.Answer;
import org.xuanhui.labprobe.ProbeFiles.Command;
import org.xuanhui.labprobe.ProbeFiles.Failure;
import org.xuanhui.labprobe.ProbeFiles.SetupPhase;

public final class MainActivity extends Activity {
    private static final String[] WIFI_PERMISSIONS = {
            Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION
    };
    private static final String[] BLE_PERMISSIONS = {
            Manifest.permission.BLUETOOTH_SCAN, Manifest.permission.BLUETOOTH_CONNECT
    };

    private final Handler main = new Handler(Looper.getMainLooper());
    private final ExecutorService io = Executors.newSingleThreadExecutor();
    private final Runnable tick = this::pollFile;
    private BoardProbe board;
    private BleObserver ble;
    private ProbeFiles files;
    private TextView status;
    private LinearLayout form;
    private SecretEntry ssidInput, wifiInput, adminInput;
    private CheckBox generateAdmin;
    private Command active, outgoing;
    private Answer outgoingAnswer;
    private Future<?> work;
    private Runnable operatorTimeout;
    private PermissionPrompt prompt;
    private int permissionCode = 100;
    private String lastUnclaimedId;
    private Credentials staged;
    private char[] activeAdmin;
    private Lab lab;
    private boolean destroyed;

    @SuppressWarnings("deprecation") // Explicit insets handling on both API 34 and API 35+.
    @Override public void onCreate(Bundle state) {
        super.onCreate(state);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE | WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        getWindow().setDecorFitsSystemWindows(false);
        makeUi();
        board = new BoardProbe(this, main);
        ble = new BleObserver(this, main);
        try { files = new ProbeFiles(getFilesDir()); }
        catch (IOException ignored) {
            status.setText("Command journal unavailable. Use fresh test-app data before another run.");
            return;
        }
        main.post(tick);
    }

    @Override protected void onResume() {
        super.onResume();
        if (board != null && permitted(WIFI_PERMISSIONS)) {
            try { board.refreshWifi(); } catch (SecurityException ignored) { }
        }
    }

    @Override protected void onDestroy() {
        Command unfinished = active;
        destroyed = true;
        abortActive();
        forgetLab();
        if (ble != null) ble.reset();
        if (board != null) board.destroy();
        io.shutdownNow();
        main.removeCallbacksAndMessages(null);
        if (unfinished != null && isSetup(unfinished)) {
            try { files.publish(unfinished.id, Answer.fail("setup_activity_closed")); }
            catch (IOException ignored) { }
        } else if (unfinished != null && unfinished.op.equals("lan_signin")) {
            try { files.publish(unfinished.id, Answer.fail("signin_activity_closed")); }
            catch (IOException ignored) { }
        }
        super.onDestroy();
    }

    private void makeUi() {
        ScrollView scroll = new ScrollView(this);
        scroll.setImportantForAutofill(View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS);
        scroll.setImportantForContentCapture(View.IMPORTANT_FOR_CONTENT_CAPTURE_NO_EXCLUDE_DESCENDANTS);
        scroll.setSaveFromParentEnabled(false);
        scroll.setOnApplyWindowInsetsListener((view, window) -> {
            android.graphics.Insets insets = window.getInsets(WindowInsets.Type.systemBars()
                    | WindowInsets.Type.displayCutout() | WindowInsets.Type.ime());
            view.setPadding(insets.left, insets.top, insets.right, insets.bottom);
            return WindowInsets.CONSUMED;
        });
        LinearLayout body = new LinearLayout(this);
        body.setOrientation(LinearLayout.VERTICAL);
        int padding = (int) (getResources().getDisplayMetrics().density * 20);
        body.setPadding(padding, padding, padding, padding);
        scroll.addView(body);
        TextView title = new TextView(this);
        title.setText("XuanHui Lab Probe");
        title.setTextSize(24);
        body.addView(title);
        status = new TextView(this);
        status.setText("Waiting for the USB test runner.");
        status.setTextSize(16);
        body.addView(status);
        Button settings = new Button(this);
        settings.setText("Android Wi-Fi settings");
        settings.setOnClickListener(view -> startActivity(new Intent(Settings.ACTION_WIFI_SETTINGS)));
        body.addView(settings);
        form = new LinearLayout(this);
        form.setOrientation(LinearLayout.VERTICAL);
        form.setVisibility(View.GONE);
        body.addView(form);
        setContentView(scroll);
    }

    private void pollFile() {
        if (destroyed) return;
        try {
            if (!publish()) return;
            Command command = files.read();
            if (command == null || command.id.equals(lastUnclaimedId)) return;
            if (active != null && !(command.op.equals("close") && command.hasOnly())) return;
            try { files.claim(command.id); }
            catch (IOException ignored) {
                lastUnclaimedId = command.id;
                stageResult(command, Answer.fail(files.exhausted() ? "command_limit" : "command_claim"));
                return;
            }
            if (active != null) {
                Command cancelled = active;
                abortActive();
                stageResult(cancelled, Answer.fail("cancelled"));
            }
            active = command;
            dispatch(command);
        } finally {
            main.postDelayed(tick, 250);
        }
    }

    private void dispatch(Command command) {
        try {
            switch (command.op) {
                case "hello":
                    if (!command.hasOnly()) throw new Failure("bad_command");
                    finish(command, Answer.ok().put("protocol", 1).put("setup_progress", true)
                            .put("configured_followup", true).put("ble_pinned_bonded", android.os.Build.VERSION.SDK_INT >= 35));
                    break;
                case "setup":
                case "setup_preview":
                    startSetup(command, new BoardProbe.Setup(command));
                    break;
                case "lan":
                case "lan_status":
                    startLan(command);
                    break;
                case "lan_attach":
                    startAttach(command, new BoardProbe.Setup(command));
                    break;
                case "lan_signin":
                    startSignin(command);
                    break;
                case "ble_open":
                    if (!command.hasOnly()) throw new Failure("bad_command");
                    status.setText("Allow Nearby Devices and approve pairing if Android asks. Scanning for the lab.");
                    withPermissions(command, BLE_PERMISSIONS, "ble_permission",
                            () -> ble.open(null, result -> finish(command, result)));
                    break;
                case "ble_pinned_open":
                    String peer = ProbeFiles.textOrEmpty(command.fields, "peer");
                    if (!command.hasOnly("peer") || !peer.matches("(?:[0-9A-F]{2}:){5}[0-9A-F]{2}"))
                        throw new Failure("bad_command");
                    if (android.os.Build.VERSION.SDK_INT < 35) throw new Failure("probe_api_unavailable");
                    status.setText("Checking the dedicated, already bonded lab. Do not approve any new pairing prompt.");
                    withPermissions(command, BLE_PERMISSIONS, "ble_permission",
                            () -> ble.open(peer, result -> finish(command, result)));
                    break;
                case "ble_poll":
                    if (!command.hasOnly()) throw new Failure("bad_command");
                    finish(command, ble.poll());
                    break;
                case "close":
                    if (!command.hasOnly()) throw new Failure("bad_command");
                    forgetLab();
                    ble.close(result -> finish(command, result));
                    break;
                default:
                    throw new Failure("bad_command");
            }
        } catch (Failure e) {
            finish(command, Answer.fail(e.reason));
        }
    }

    private static boolean isSetup(Command command) {
        return command.op.equals("setup") || command.op.equals("setup_preview");
    }

    private boolean setupPhase(Command command, SetupPhase phase) {
        try {
            files.publishSetupPhase(command.id, phase);
            return true;
        } catch (IOException ignored) {
            finish(command, Answer.fail("setup_progress_unavailable"));
            return false;
        }
    }

    private void startSetup(Command command, BoardProbe.Setup setup) {
        forgetLab();
        ble.reset();
        clearForm();
        if (!setupPhase(command, SetupPhase.VERIFYING)) return;
        status.setText("Checking the dedicated board. Stay on its open setup Wi-Fi and keep the probe open. "
                + "Allow precise location when Android asks.");
        withPermissions(command, WIFI_PERMISSIONS, "wifi_permission", () -> {
            LocationManager location = getSystemService(LocationManager.class);
            if (location == null || !location.isLocationEnabled()) {
                finish(command, Answer.fail("location_disabled"));
                return;
            }
            try { board.trackWifi(); }
            catch (SecurityException ignored) { finish(command, Answer.fail("wifi_permission")); return; }
            runIo(command, () -> board.preflight(setup), pin -> showSetup(command, pin));
        });
    }

    private void showSetup(Command command, BoardProbe.Pin pin) {
        boolean preview = command.op.equals("setup_preview");
        status.setText(preview ? "Read-only setup preview. The board was verified; no credentials or submission are enabled."
                : (pin.setup.afterConnectionFailure
                ? "Verified the lab board is still unconfigured after the last Wi-Fi failure. This is a new setup. "
                : "Verified the empty lab board. ")
                + "Enter the lab Wi-Fi credentials here and tap Send once. The USB command cannot read these fields.");
        ssidInput = new SecretEntry("Lab Wi-Fi SSID", true);
        wifiInput = new SecretEntry("Wi-Fi password (empty only for open Wi-Fi)", false);
        adminInput = new SecretEntry("New board admin password", false);
        form.addView(ssidInput);
        form.addView(wifiInput);
        form.addView(adminInput);
        if (pin.setup.target != null && !preview) {
            ssidInput.setText(pin.setup.target);
            ssidInput.setEnabled(false);
            TextView note = new TextView(this);
            note.setText("The USB runner supplied the lab SSID. Only enter passwords if you expect this run.");
            form.addView(note);
        }
        generateAdmin = new CheckBox(this);
        generateAdmin.setText("Generate a phone-only admin password (not recoverable)");
        generateAdmin.setOnCheckedChangeListener((button, checked) -> {
            adminInput.setText(null);
            adminInput.setEnabled(!checked);
        });
        form.addView(generateAdmin);
        Button submit = new Button(this);
        submit.setText("Send once to board");
        submit.setFilterTouchesWhenObscured(true);
        if (!preview) submit.setOnClickListener(view -> submitForm(command, pin));
        form.addView(submit);
        if (preview) {
            ssidInput.setEnabled(false);
            wifiInput.setEnabled(false);
            adminInput.setEnabled(false);
            generateAdmin.setEnabled(false);
            submit.setEnabled(false);
        }
        Button cancel = new Button(this);
        cancel.setText("Cancel setup");
        cancel.setEnabled(!preview);
        cancel.setOnClickListener(view -> finish(command, Answer.fail("cancelled")));
        form.addView(cancel);
        form.setVisibility(View.VISIBLE);
        if (!setupPhase(command, SetupPhase.FORM_READY)) return;
        if (preview) {
            active = null;
            stageResult(command, Answer.ok().put("form_enabled", false));
            return; // Keep the disabled preview visible until the runner closes it.
        }
        operatorTimeout = () -> finish(command, Answer.fail("operator_timeout"));
        main.postDelayed(operatorTimeout, 150_000);
    }

    private void submitForm(Command command, BoardProbe.Pin pin) {
        if (active != command || ssidInput == null) return;
        String ssid = ssidInput.getText().toString();
        char[] wifi = copySecret(wifiInput.getText());
        char[] admin = generateAdmin.isChecked() ? localPassword() : copySecret(adminInput.getText());
        if (!BoardProbe.validSsid(ssid) || !pin.permitsTarget(ssid)
                || !(wifi.length == 0 || validSecret(wifi, 8, 63)) || !validSecret(admin, 8, 64)) {
            wipe(wifi);
            wipe(admin);
            status.setText("Use the distinct lab SSID (1–32 UTF-8 bytes), a Wi-Fi password of 8–63 bytes "
                    + "or empty for open Wi-Fi, and an admin password of 8–64 bytes.");
            return;
        }
        // Durably mark this ID before any POST can be attempted. Never continue
        // if the phase cannot be recorded; no password is included in it.
        if (!setupPhase(command, SetupPhase.SUBMITTING)) {
            wipe(wifi);
            wipe(admin);
            return;
        }
        hideKeyboard();
        clearForm();
        clearOperatorTimeout();
        status.setText("Rechecking the board and sending setup once. Leave the phone on setup Wi-Fi for now.");
        Credentials local = new Credentials(ssid, wifi, admin);
        staged = local;
        runIo(command, () -> board.submitSetup(pin, ssid, wifi, admin), answer -> {
            if (answer.reason == null) {
                lab = new Lab(pin, local.ssid, local.admin);
                local.admin = null;
            }
            finish(command, answer);
        });
    }

    private void startLan(Command command) throws Failure {
        if (!command.hasOnly("ip")) throw new Failure("bad_command");
        Inet4Address ip = BoardProbe.privateIp(ProbeFiles.textOrEmpty(command.fields, "ip"));
        if (ip == null) throw new Failure("bad_command");
        Lab current = lab;
        boolean login = command.op.equals("lan");
        if (current == null || (login && current.admin == null)) throw new Failure("setup_required");
        if (!login && !ip.equals(current.verifiedIp)) throw new Failure("lan_required");
        if (!permitted(WIFI_PERMISSIONS)) throw new Failure("wifi_permission");
        status.setText(login ? "Join the same lab Wi-Fi in Android settings, then return here for the LAN proof."
                : "Checking the pinned LAN status without logging in or touching the BLE link.");
        char[] admin = login ? current.admin.clone() : null;
        activeAdmin = admin;
        runIo(command, () -> board.lan(current.pin, current.ssid, admin, ip, login), answer -> {
            if (login && (answer.reason == null || Boolean.TRUE.equals(answer.fields.get("anonymous_status_verified")))) {
                current.verifiedIp = ip;
            }
            finish(command, answer);
        });
    }

    private void startAttach(Command command, BoardProbe.Setup expected) throws Failure {
        Inet4Address ip = BoardProbe.privateIp(ProbeFiles.textOrEmpty(command.fields, "ip"));
        if (ip == null || lab != null) throw new Failure("bad_command");
        status.setText("Checking the existing lab Wi-Fi connection. This cannot change the board's setup.");
        withPermissions(command, WIFI_PERMISSIONS, "wifi_permission", () -> {
            LocationManager location = getSystemService(LocationManager.class);
            if (location == null || !location.isLocationEnabled()) {
                finish(command, Answer.fail("location_disabled"));
                return;
            }
            try { board.trackWifi(); }
            catch (SecurityException ignored) { finish(command, Answer.fail("wifi_permission")); return; }
            runIo(command, () -> board.attachLan(expected, ip), pin -> {
                lab = new Lab(pin, expected.target, null);
                lab.verifiedIp = ip;
                finish(command, Answer.ok().put("boot", pin.boot).put("http", 200));
            });
        });
    }

    private void startSignin(Command command) throws Failure {
        Lab current = lab;
        if (!command.hasOnly() || current == null || current.pin.ap != null
                || current.verifiedIp == null || current.signinOffered) throw new Failure("lan_required");
        if (!permitted(WIFI_PERMISSIONS)) throw new Failure("wifi_permission");
        current.signinOffered = true;
        status.setText("Existing board verified. Enter the admin password you just set. There is no Wi-Fi setup here.");
        adminInput = new SecretEntry("Existing board admin password", false);
        form.addView(adminInput);
        Button signIn = new Button(this);
        signIn.setText("Sign in once");
        signIn.setFilterTouchesWhenObscured(true);
        signIn.setOnClickListener(view -> {
            if (active != command || adminInput == null) return;
            char[] admin = copySecret(adminInput.getText());
            if (!validSecret(admin, 8, 64)) {
                wipe(admin);
                status.setText("Enter the existing admin password (8–64 UTF-8 bytes). No request was sent.");
                return;
            }
            if (!setupPhase(command, SetupPhase.SUBMITTING)) { wipe(admin); return; }
            hideKeyboard();
            clearForm();
            clearOperatorTimeout();
            activeAdmin = admin;
            status.setText("Verifying sign-in and signing out. Please leave the probe open.");
            runIo(command, () -> board.lan(current.pin, current.ssid, admin, current.verifiedIp, true),
                    answer -> finish(command, answer));
        });
        form.addView(signIn);
        Button skip = new Button(this);
        skip.setText("Skip sign-in; continue BLE test");
        skip.setOnClickListener(view -> finish(command, Answer.fail("signin_skipped")));
        form.addView(skip);
        form.setVisibility(View.VISIBLE);
        if (!setupPhase(command, SetupPhase.FORM_READY)) return;
        operatorTimeout = () -> finish(command, Answer.fail("operator_timeout"));
        main.postDelayed(operatorTimeout, 150_000);
    }

    private void withPermissions(Command command, String[] permissions, String reason, Runnable ready) {
        if (permitted(permissions)) { ready.run(); return; }
        PermissionPrompt pending = new PermissionPrompt(command, ++permissionCode, permissions, reason, ready);
        prompt = pending;
        try { requestPermissions(permissions, pending.code); }
        catch (SecurityException ignored) { finish(command, Answer.fail(reason)); return; }
        main.postDelayed(() -> {
            if (prompt == pending) finish(command, Answer.fail(reason));
        }, 45_000);
    }

    @Override public void onRequestPermissionsResult(int code, String[] permissions, int[] results) {
        super.onRequestPermissionsResult(code, permissions, results);
        PermissionPrompt pending = prompt;
        if (pending == null || code != pending.code || active != pending.command) return;
        prompt = null;
        if (permitted(pending.permissions)) pending.ready.run();
        else finish(pending.command, Answer.fail(pending.reason));
    }

    private boolean permitted(String[] permissions) {
        for (String permission : permissions) {
            if (checkSelfPermission(permission) != PackageManager.PERMISSION_GRANTED) return false;
        }
        return true;
    }

    private interface Job<T> { T run() throws Failure, InterruptedException; }

    private <T> void runIo(Command command, Job<T> job, Consumer<T> complete) {
        work = io.submit(() -> {
            try {
                T value = job.run();
                main.post(() -> {
                    if (!destroyed && command == active) {
                        work = null;
                        complete.accept(value);
                    }
                });
            } catch (Failure e) {
                main.post(() -> finish(command, Answer.fail(e.reason)));
            } catch (InterruptedException ignored) {
                Thread.currentThread().interrupt();
            } catch (RuntimeException ignored) {
                main.post(() -> finish(command, Answer.fail("internal")));
            } catch (LinkageError ignored) {
                main.post(() -> finish(command, Answer.fail("probe_api_unavailable")));
            }
        });
    }

    private void finish(Command command, Answer answer) {
        if (destroyed || active != command) return;
        active = null;
        work = null;
        prompt = null;
        clearOperatorTimeout();
        clearSecrets();
        if (answer.reason != null) status.setText("Probe did not complete: " + answer.reason);
        else if (command.op.equals("setup")) status.setText("Setup attempted once. Do not send again. "
                + "Wait for the runner to confirm the board joined and ask you to switch Wi-Fi.");
        else if (ble.isOpen()) status.setText("BLE subscribed. Leave the probe open for the test.");
        else status.setText("Probe ready. Waiting for the USB test runner.");
        stageResult(command, answer);
    }

    private void stageResult(Command command, Answer answer) {
        outgoing = command;
        outgoingAnswer = answer;
        publish();
    }

    private boolean publish() {
        if (outgoing == null) return true;
        try { files.publish(outgoing.id, outgoingAnswer); }
        catch (IOException ignored) {
            status.setText("USB result file unavailable. Close the activity to disconnect if needed.");
            return false;
        }
        outgoing = null;
        outgoingAnswer = null;
        return true;
    }

    private void abortActive() {
        active = null;
        prompt = null;
        if (work != null) work.cancel(true);
        work = null;
        if (board != null) board.cancelIo();
        clearOperatorTimeout();
        clearSecrets();
    }

    private void clearOperatorTimeout() {
        if (operatorTimeout != null) main.removeCallbacks(operatorTimeout);
        operatorTimeout = null;
    }

    private void clearSecrets() {
        if (staged != null) { wipe(staged.wifi); wipe(staged.admin); }
        staged = null;
        wipe(activeAdmin);
        activeAdmin = null;
        hideKeyboard();
        clearForm();
    }

    private void clearForm() {
        if (ssidInput != null) { ssidInput.setText(null); ssidInput.clearFocus(); }
        if (wifiInput != null) { wifiInput.setText(null); wifiInput.clearFocus(); }
        if (adminInput != null) { adminInput.setText(null); adminInput.clearFocus(); }
        if (form != null) { form.removeAllViews(); form.setVisibility(View.GONE); }
        ssidInput = wifiInput = adminInput = null;
        generateAdmin = null;
    }

    private void hideKeyboard() {
        if (ssidInput == null && wifiInput == null && adminInput == null) return;
        InputMethodManager keyboard = getSystemService(InputMethodManager.class);
        if (keyboard != null && form != null) keyboard.hideSoftInputFromWindow(form.getWindowToken(), 0);
    }

    private void forgetLab() {
        if (lab != null) wipe(lab.admin);
        lab = null;
    }

    private static void wipe(char[] chars) { if (chars != null) Arrays.fill(chars, '\0'); }

    private static char[] copySecret(CharSequence source) {
        char[] value = new char[source.length()];
        TextUtils.getChars(source, 0, source.length(), value, 0);
        return value;
    }

    private static boolean validSecret(char[] value, int min, int max) {
        for (char c : value) if (c == '\0' || c == '\r' || c == '\n') return false;
        try {
            ByteBuffer encoded = StandardCharsets.UTF_8.newEncoder().encode(CharBuffer.wrap(value));
            int length = encoded.remaining();
            if (encoded.hasArray()) Arrays.fill(encoded.array(), (byte) 0);
            return length >= min && length <= max;
        } catch (CharacterCodingException ignored) { return false; }
    }

    private static char[] localPassword() {
        byte[] random = new byte[16];
        new SecureRandom().nextBytes(random);
        char[] password = new char[random.length * 2];
        String digits = "0123456789abcdef";
        for (int i = 0; i < random.length; ++i) {
            password[2 * i] = digits.charAt((random[i] & 255) >>> 4);
            password[2 * i + 1] = digits.charAt(random[i] & 15);
        }
        Arrays.fill(random, (byte) 0);
        return password;
    }

    private final class SecretEntry extends EditText {
        SecretEntry(String hint, boolean visible) {
            super(MainActivity.this);
            setSingleLine(true);
            setInputType(InputType.TYPE_CLASS_TEXT | (visible ? InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD
                    : InputType.TYPE_TEXT_VARIATION_PASSWORD)
                    | InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS);
            setHint(hint);
            setImeOptions(EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING | EditorInfo.IME_FLAG_NO_EXTRACT_UI);
            setSaveEnabled(false);
            setFreezesText(false);
            setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
            setFilterTouchesWhenObscured(true);
            setLongClickable(false);
            setTextClassifier(TextClassifier.NO_OP);
            setFilters(new InputFilter[] {new InputFilter.LengthFilter(128)});
            setOnDragListener((view, event) -> true);
            ActionMode.Callback disabled = new ActionMode.Callback() {
                @Override public boolean onCreateActionMode(ActionMode mode, Menu menu) { return false; }
                @Override public boolean onPrepareActionMode(ActionMode mode, Menu menu) { return false; }
                @Override public boolean onActionItemClicked(ActionMode mode, MenuItem item) { return false; }
                @Override public void onDestroyActionMode(ActionMode mode) { }
            };
            setCustomSelectionActionModeCallback(disabled);
            setCustomInsertionActionModeCallback(disabled);
        }

        @Override public boolean onTextContextMenuItem(int id) { return false; }
    }

    private static final class Lab {
        final BoardProbe.Pin pin;
        final String ssid;
        final char[] admin;
        Inet4Address verifiedIp;
        boolean signinOffered;

        Lab(BoardProbe.Pin pin, String ssid, char[] admin) {
            this.pin = pin;
            this.ssid = ssid;
            this.admin = admin;
        }
    }

    private static final class Credentials {
        final String ssid;
        final char[] wifi;
        char[] admin;

        Credentials(String ssid, char[] wifi, char[] admin) {
            this.ssid = ssid;
            this.wifi = wifi;
            this.admin = admin;
        }
    }

    private static final class PermissionPrompt {
        final Command command;
        final int code;
        final String[] permissions;
        final String reason;
        final Runnable ready;

        PermissionPrompt(Command command, int code, String[] permissions, String reason, Runnable ready) {
            this.command = command;
            this.code = code;
            this.permissions = permissions;
            this.reason = reason;
            this.ready = ready;
        }
    }
}
