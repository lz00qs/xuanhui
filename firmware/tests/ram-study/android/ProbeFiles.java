package org.xuanhui.labprobe;

import android.util.JsonReader;
import android.util.JsonToken;

import org.json.JSONObject;

import java.io.ByteArrayInputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStreamReader;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.StandardCopyOption;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Set;
import java.util.regex.Pattern;

/** Private USB inbox/outbox. The durable claim precedes any side effects. */
final class ProbeFiles {
    private static final int COMMAND_LIMIT = 1024;
    private static final int MAX_IDS = 512;
    private static final Pattern ID = Pattern.compile("[A-Za-z0-9_.-]{1,96}");
    private final File directory;
    private final Set<String> handled = new HashSet<>();

    ProbeFiles(File directory) throws IOException {
        this.directory = directory;
        File journal = new File(directory, "handled.ids");
        if (!journal.exists()) return;
        if (journal.length() > MAX_IDS * 97L) throw new IOException();
        for (String id : Files.readAllLines(journal.toPath(), StandardCharsets.US_ASCII)) {
            if (!ID.matcher(id).matches() || !handled.add(id) || handled.size() > MAX_IDS) {
                throw new IOException();
            }
        }
    }

    Command read() {
        try (FileInputStream in = new FileInputStream(new File(directory, "command.json"))) {
            byte[] line = in.readNBytes(COMMAND_LIMIT + 1);
            if (line.length < 2 || line.length > COMMAND_LIMIT || line[line.length - 1] != '\n') {
                return null; // The host may still be writing this command.
            }
            for (int i = 0; i < line.length - 1; ++i) {
                if (line[i] == '\n' || line[i] == '\r') return null;
            }
            Map<String, Object> fields = object(line);
            String id = text(fields, "id");
            if (!ID.matcher(id).matches() || handled.contains(id)) return null;
            return new Command(id, textOrEmpty(fields, "op"), fields);
        } catch (IOException | IllegalStateException ignored) {
            return null;
        }
    }

    boolean exhausted() { return handled.size() >= MAX_IDS; }

    void claim(String id) throws IOException {
        if (exhausted() || handled.contains(id)) throw new IOException();
        String claims = String.join("\n", handled);
        atomicWrite("handled.ids", (claims + (claims.isEmpty() ? "" : "\n") + id + "\n")
                .getBytes(StandardCharsets.US_ASCII));
        handled.add(id);
    }

    void publish(String id, Answer answer) throws IOException {
        Map<String, Object> result = new LinkedHashMap<>();
        result.put("id", id);
        result.put("ok", answer.reason == null);
        if (answer.reason != null) result.put("reason", answer.reason);
        result.putAll(answer.fields);
        atomicWrite("result.json", (new JSONObject(result) + "\n").getBytes(StandardCharsets.UTF_8));
    }

    enum SetupPhase {
        VERIFYING("verifying"), FORM_READY("form_ready"), SUBMITTING("submitting");

        final String wire;
        SetupPhase(String wire) { this.wire = wire; }
    }

    void publishSetupPhase(String id, SetupPhase phase) throws IOException {
        // No form values, network identifiers, or HTTP body in this file.
        atomicWrite("setup-phase.json", (new JSONObject(Map.of("id", id, "phase", phase.wire)) + "\n")
                .getBytes(StandardCharsets.US_ASCII));
    }

    private void atomicWrite(String name, byte[] value) throws IOException {
        File staging = new File(directory, name + ".tmp");
        try (FileOutputStream out = new FileOutputStream(staging)) {
            out.write(value);
            out.getFD().sync();
        }
        Files.move(staging.toPath(), new File(directory, name).toPath(),
                StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING);
    }

    // A bounded caller owns the byte buffer. No response or parse exception is logged.
    static Map<String, Object> object(byte[] bytes) throws IOException {
        try (JsonReader json = new JsonReader(new InputStreamReader(new ByteArrayInputStream(bytes),
                StandardCharsets.UTF_8.newDecoder()))) {
            Map<String, Object> result = new LinkedHashMap<>();
            json.beginObject();
            while (json.hasNext()) {
                String key = json.nextName();
                if (result.containsKey(key)) throw new IOException();
                Object value = null;
                if (json.peek() == JsonToken.STRING) value = json.nextString();
                else if (json.peek() == JsonToken.BOOLEAN) value = json.nextBoolean();
                else json.skipValue();
                result.put(key, value);
            }
            json.endObject();
            if (json.peek() != JsonToken.END_DOCUMENT) throw new IOException();
            return result;
        } catch (IllegalStateException ignored) {
            throw new IOException();
        }
    }

    static String text(Map<String, Object> fields, String name) throws IOException {
        if (fields.get(name) instanceof String) return (String) fields.get(name);
        throw new IOException();
    }

    static String textOrEmpty(Map<String, Object> fields, String name) {
        return fields.get(name) instanceof String ? (String) fields.get(name) : "";
    }

    static boolean bool(Map<String, Object> fields, String name) throws IOException {
        if (fields.get(name) instanceof Boolean) return (Boolean) fields.get(name);
        throw new IOException();
    }

    static final class Command {
        final String id, op;
        final Map<String, Object> fields;

        Command(String id, String op, Map<String, Object> fields) {
            this.id = id;
            this.op = op;
            this.fields = fields;
        }

        boolean hasOnly(String... allowed) {
            Set<String> names = new HashSet<>(Set.of("id", "op"));
            for (String name : allowed) names.add(name);
            return names.containsAll(fields.keySet());
        }
    }

    static final class Answer {
        final String reason;
        final Map<String, Object> fields = new LinkedHashMap<>();

        Answer(String reason) { this.reason = reason; }
        static Answer ok() { return new Answer(null); }
        static Answer fail(String reason) { return new Answer(reason); }

        Answer put(String key, Object value) {
            fields.put(key, value);
            return this;
        }
    }

    static final class Failure extends Exception {
        private static final long serialVersionUID = 1L;
        final String reason;

        Failure(String reason) { this.reason = reason; }
    }
}
