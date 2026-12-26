package top.hylcreative.xuanhui;

import android.content.Context;
import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyProperties;
import android.util.AtomicFile;
import android.util.Base64;

import java.io.File;
import java.io.FileNotFoundException;
import java.io.FileOutputStream;
import java.io.IOException;
import java.security.GeneralSecurityException;
import java.security.KeyStore;
import java.security.MessageDigest;
import java.util.Arrays;

import javax.crypto.Cipher;
import javax.crypto.KeyGenerator;
import javax.crypto.SecretKey;
import javax.crypto.spec.GCMParameterSpec;

import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;

import static java.nio.charset.StandardCharsets.UTF_8;

/** Flutter dispatches this channel on one serial background queue. */
final class Credentials implements MethodChannel.MethodCallHandler {
    private static final String STORE = "AndroidKeyStore";
    private static final String ALIAS = "top.hylcreative.xuanhui.credentials.v1";
    private static final int IV_SIZE = 12;
    private static final int TAG_BITS = 128;
    private final Context context;

    Credentials(Context context) {
        this.context = context;
    }

    @Override public void onMethodCall(MethodCall call, MethodChannel.Result result) {
        String key = call.argument("key");
        if (key == null || key.isEmpty()) {
            result.error("bad_arguments", "Missing lamp key", null);
            return;
        }
        try {
            byte[] name = key.getBytes(UTF_8);
            byte[] digest = MessageDigest.getInstance("SHA-256").digest(name);
            String id = Base64.encodeToString(digest, Base64.NO_WRAP | Base64.URL_SAFE | Base64.NO_PADDING);
            AtomicFile file = new AtomicFile(new File(context.getNoBackupFilesDir(), "lamp-v1-" + id));
            switch (call.method) {
                case "read":
                    result.success(read(file, name));
                    return;
                case "write":
                    String value = call.argument("value");
                    if (value == null) {
                        result.error("bad_arguments", "Missing credential", null);
                        return;
                    }
                    write(file, name, value);
                    break;
                case "delete":
                    file.delete();
                    break;
                default:
                    result.notImplemented();
                    return;
            }
            result.success(null);
        } catch (IOException | GeneralSecurityException | RuntimeException error) {
            // The caller can keep an in-memory session. Never log the request or store plaintext.
            result.error("credential_store", "Credential storage unavailable", null);
        }
    }

    private static SecretKey secret(boolean create) throws GeneralSecurityException, IOException {
        KeyStore store = KeyStore.getInstance(STORE);
        store.load(null);
        SecretKey key = (SecretKey) store.getKey(ALIAS, null);
        if (key != null || !create) return key;
        KeyGenerator generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, STORE);
        generator.init(new KeyGenParameterSpec.Builder(ALIAS,
                KeyProperties.PURPOSE_ENCRYPT | KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build());
        return generator.generateKey();
    }

    private static String read(AtomicFile file, byte[] name) throws IOException, GeneralSecurityException {
        final byte[] record;
        try {
            record = file.readFully();
        } catch (FileNotFoundException missing) {
            return null;
        }
        if (record.length < IV_SIZE + TAG_BITS / 8) throw new IOException();
        SecretKey key = secret(false);
        if (key == null) return null;
        Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(Cipher.DECRYPT_MODE, key, new GCMParameterSpec(TAG_BITS, record, 0, IV_SIZE));
        cipher.updateAAD(name);
        byte[] plain = cipher.doFinal(record, IV_SIZE, record.length - IV_SIZE);
        try {
            return new String(plain, UTF_8);
        } finally {
            Arrays.fill(plain, (byte) 0);
        }
    }

    private static void write(AtomicFile file, byte[] name, String value)
            throws IOException, GeneralSecurityException {
        Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(Cipher.ENCRYPT_MODE, secret(true));
        cipher.updateAAD(name);
        byte[] iv = cipher.getIV();
        if (iv.length != IV_SIZE) throw new GeneralSecurityException();
        byte[] plain = value.getBytes(UTF_8);
        final byte[] encrypted;
        try {
            encrypted = cipher.doFinal(plain);
        } finally {
            Arrays.fill(plain, (byte) 0);
        }
        FileOutputStream out = file.startWrite();
        try {
            out.write(iv);
            out.write(encrypted);
            file.finishWrite(out);
        } catch (IOException | RuntimeException error) {
            file.failWrite(out);
            throw error;
        }
    }
}
