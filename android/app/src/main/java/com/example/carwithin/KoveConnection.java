package com.example.carwithin;

import android.content.Context;
import java.io.*;
import java.net.*;
import java.nio.charset.StandardCharsets;
import org.json.JSONObject;

/**
 * 凯越 800X（EY）输出：TCP 11111 视频 + 11113 控制。
 * 帧格式：AA BB CC + func + seq LE16 + checksum LE16 + len LE32 + payload。
 */
final class KoveConnection {
    interface Listener { void log(String message); }

    private static final String HOST = "192.168.13.1";
    private static final int VIDEO_PORT = 11111;
    private static final int CONTROL_PORT = 11113;
    private static final byte[] MAGIC = {(byte) 0xAA, (byte) 0xBB, (byte) 0xCC};

    private final Context context;
    private final StreamProfile profile;
    private final Listener listener;
    private Socket video;
    private Socket control;
    private DataOutputStream videoOut;
    private DataOutputStream controlOut;
    private int sequence;
    private KoveWeather weather;

    KoveConnection(Context context, StreamProfile profile, Listener listener) {
        this.context = context.getApplicationContext();
        this.profile = profile;
        this.listener = listener;
    }

    synchronized void start() throws IOException {
        control = connect(CONTROL_PORT);
        controlOut = new DataOutputStream(new BufferedOutputStream(control.getOutputStream()));
        sendControl("{\"fun\":\"time\",\"data\":{\"timeZone\":\"8\",\"timestamp\":\"" + System.currentTimeMillis() / 1000 + "\"}}");
        sendControl("{\"fun\":\"activate\",\"type\":\"1\"}");

        video = connect(VIDEO_PORT);
        videoOut = new DataOutputStream(new BufferedOutputStream(video.getOutputStream()));
        // 必须先发 MIRROR_START，车机才会回 OK 参数。
        sendFrame(0x04, new byte[]{
                (byte) (profile.width() & 0xFF), (byte) ((profile.width() >> 8) & 0xFF),
                (byte) (profile.height() & 0xFF), (byte) ((profile.height() >> 8) & 0xFF)
        });
        String ok = readOk(video, 2500);
        if (ok == null) listener.log("凯越：未收到 OK 参数，继续尝试发送");
        else listener.log("凯越：收到 " + ok);
        sendFrame(0x06, new byte[]{
                (byte) (profile.height() & 0xFF), (byte) ((profile.height() >> 8) & 0xFF),
                (byte) (profile.width() & 0xFF), (byte) ((profile.width() >> 8) & 0xFF)
        });
        listener.log("凯越：11111/11113 已连接，" + profile.width() + "×" + profile.height()
                + " @" + profile.fps() + "fps");
        weather = new KoveWeather(context, this::sendWeather);
        weather.start();
    }

    private Socket connect(int port) throws IOException {
        Socket socket = new Socket();
        socket.setTcpNoDelay(true);
        socket.connect(new InetSocketAddress(HOST, port), 3000);
        socket.setSoTimeout(3000);
        return socket;
    }

    private String readOk(Socket socket, long timeoutMs) {
        try {
            socket.setSoTimeout((int) timeoutMs);
            InputStream input = socket.getInputStream();
            byte[] buffer = new byte[32];
            int count = input.read(buffer);
            if (count <= 0) return null;
            StringBuilder text = new StringBuilder();
            for (int i = 0; i < count; i++) {
                int value = buffer[i] & 0xFF;
                text.append(value >= 32 && value < 127 ? (char) value : '.');
            }
            return text.toString();
        } catch (IOException e) {
            return null;
        } finally {
            try { socket.setSoTimeout(0); } catch (IOException ignored) {}
        }
    }

    synchronized void sendAvc(byte[] data, long timestamp, boolean key) throws IOException {
        if (videoOut == null) return;
        int stamp = (int) (timestamp & 0xFFFFFFFFL);
        ByteArrayOutputStream payload = new ByteArrayOutputStream(4 + data.length);
        payload.write(stamp & 0xFF);
        payload.write((stamp >> 8) & 0xFF);
        payload.write((stamp >> 16) & 0xFF);
        payload.write((stamp >> 24) & 0xFF);
        payload.write(data);
        sendFrame(0x00, payload.toByteArray());
    }

    synchronized void sendWeather(JSONObject data) throws IOException {
        if (control == null || control.isClosed()) reconnectControl();
        JSONObject object = new JSONObject();
        try {
            object.put("fun", "weather");
            object.put("data", data);
        } catch (Exception ignored) {}
        sendControl(object.toString());
    }

    private void reconnectControl() throws IOException {
        closeQuietly(control);
        control = connect(CONTROL_PORT);
        controlOut = new DataOutputStream(new BufferedOutputStream(control.getOutputStream()));
        sendControl("{\"fun\":\"activate\",\"type\":\"1\"}");
    }

    private synchronized void sendControl(String json) throws IOException {
        if (controlOut == null) return;
        byte[] bytes = json.getBytes(StandardCharsets.UTF_8);
        controlOut.write('E');
        controlOut.write('Y');
        writeBe32(controlOut, bytes.length);
        writeBe32(controlOut, 0);
        controlOut.write(bytes);
        controlOut.flush();
    }

    private synchronized void sendFrame(int function, byte[] payload) throws IOException {
        if (function == 0x00 && videoOut == null) return;
        DataOutputStream out = function == 0x00 ? videoOut : videoOut;
        if (out == null) return;
        out.write(MAGIC);
        out.write(function);
        writeLe16(out, sequence++ & 0xFFFF);
        writeLe16(out, 0);
        writeLe32(out, payload.length);
        out.write(payload);
        out.flush();
    }

    private static void writeLe16(DataOutputStream out, int value) throws IOException {
        out.write(value & 0xFF);
        out.write((value >> 8) & 0xFF);
    }

    private static void writeLe32(DataOutputStream out, int value) throws IOException {
        out.write(value & 0xFF);
        out.write((value >> 8) & 0xFF);
        out.write((value >> 16) & 0xFF);
        out.write((value >> 24) & 0xFF);
    }

    private static void writeBe32(DataOutputStream out, int value) throws IOException {
        out.write((value >> 24) & 0xFF);
        out.write((value >> 16) & 0xFF);
        out.write((value >> 8) & 0xFF);
        out.write(value & 0xFF);
    }

    private static void closeQuietly(Closeable closeable) {
        if (closeable == null) return;
        try { closeable.close(); } catch (IOException ignored) {}
    }

    synchronized void stop() {
        if (weather != null) { weather.stop(); weather = null; }
        closeQuietly(videoOut); closeQuietly(controlOut);
        closeQuietly(video); closeQuietly(control);
        videoOut = null; controlOut = null; video = null; control = null;
    }
}
