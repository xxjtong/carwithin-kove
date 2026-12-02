package com.example.carwithin;

import android.content.Context;
import java.io.*;
import java.net.*;
import java.nio.charset.StandardCharsets;
import org.json.JSONObject;

/**
 * 凯越 800X（EY）输出：TCP 11111 视频 + 11113 控制。
 * 帧格式：AA BB CC + func + seq LE16 + checksum LE16 + len LE32 + payload。
 *
 * 与 iOS 定制版 KoveOutput 对齐的行为：
 *  - 连上 11111 后先发 0x04 MIRROR_START，等待裸 13 字节 OK；
 *  - 解析车机 0x0F 心跳与 11113 控制帧，收到 OK 前不推流；
 *  - 每 30 帧补发一次 0x06 WIDTH_HEIGHT（高在前，与真机一致）；
 *  - 收到 OK 后请求一次关键帧；
 *  - 控制通道断开后，下次天气更新自动重连并补发 activate。
 */
final class KoveConnection {
    interface Listener { void log(String message); }

    static final String DEFAULT_HOST = KoveSettings.DEFAULT_HOST;
    private static final int VIDEO_PORT = 11111;
    private static final int CONTROL_PORT = 11113;
    private static final byte[] MAGIC = {(byte) 0xAA, (byte) 0xBB, (byte) 0xCC};

    private final Context context;
    private final StreamProfile profile;
    private final String host;
    private final Listener listener;

    private volatile Socket video;
    private volatile Socket control;
    private DataOutputStream videoOut;
    private DataOutputStream controlOut;
    private volatile boolean videoReady;
    private volatile boolean controlReady;
    private volatile boolean stopped;
    private volatile boolean keyframeWanted;
    private int sequence;
    private int videoFrames;
    private KoveWeather weather;
    private JSONObject latestWeather;
    private long lastHeartbeatLog;

    KoveConnection(Context context, StreamProfile profile, String host, Listener listener) {
        this.context = context.getApplicationContext();
        this.profile = profile;
        this.host = host == null || host.isBlank() ? DEFAULT_HOST : host.trim();
        this.listener = listener;
    }

    synchronized void start() throws IOException {
        if (stopped) return;
        Socket controlSocket = connect(CONTROL_PORT);
        if (stopped) { closeQuietly(controlSocket); return; }
        control = controlSocket;
        controlOut = new DataOutputStream(new BufferedOutputStream(controlSocket.getOutputStream()));
        controlReady = true;
        startControlReader(controlSocket);
        sendControl("{\"fun\":\"time\",\"data\":{\"timeZone\":\"8\",\"timestamp\":\""
                + System.currentTimeMillis() / 1000 + "\"}}");
        sendControl("{\"fun\":\"activate\",\"type\":\"1\"}");

        Socket videoSocket = connect(VIDEO_PORT);
        if (stopped) { closeQuietly(videoSocket); return; }
        video = videoSocket;
        videoOut = new DataOutputStream(new BufferedOutputStream(videoSocket.getOutputStream()));
        startVideoReader(videoSocket);
        // 必须先发 MIRROR_START，车机才会回 OK 参数。
        sendFrame(0x04, whPayload(profile.width(), profile.height()));
        listener.log("凯越：已连接 " + host + ":11111/11113，" + profile.width() + "×" + profile.height()
                + " @" + profile.fps() + "fps，等待车机 OK");

        Thread watchdog = new Thread(() -> {
            try {
                Thread.sleep(3500);
            } catch (InterruptedException ignored) {
                return;
            }
            if (!stopped && !videoReady) {
                listener.log("凯越：3.5 秒内未收到车机 OK；请确认已连车机热点、仪表在投屏/导航页");
            }
        }, "kove-watchdog");
        watchdog.setDaemon(true);
        watchdog.start();

        startWeather();
    }

    /** 天气开关可能晚于连接开启（例如刚授予定位权限），支持运行中补启动。 */
    synchronized void startWeather() {
        if (stopped) return;
        boolean enabled = context.getSharedPreferences("projection", Context.MODE_PRIVATE)
                .getBoolean(KoveSettings.WEATHER, true);
        if (!enabled || weather != null) return;
        KoveWeather next = new KoveWeather(context, this::updateWeather, listener::log);
        if (next.start()) {
            weather = next;
        } else {
            next.stop();
        }
    }

    private Socket connect(int port) throws IOException {
        Socket socket = new Socket();
        socket.setTcpNoDelay(true);
        socket.connect(new InetSocketAddress(host, port), 3000);
        return socket;
    }

    private void startVideoReader(Socket socket) {
        Thread thread = new Thread(() -> {
            try (DataInputStream input = new DataInputStream(new BufferedInputStream(socket.getInputStream()))) {
                while (!stopped) {
                    int first = input.read();
                    if (first < 0) break;
                    if (first == 0x4F) { // 'O'：裸 13 字节 OK
                        byte[] rest = new byte[12];
                        input.readFully(rest);
                        if (rest[0] == 'K') handleOk(rest);
                        continue;
                    }
                    if (first != 0xAA) continue;
                    byte[] magic = new byte[2];
                    input.readFully(magic);
                    if (magic[0] != (byte) 0xBB || magic[1] != (byte) 0xCC) continue;
                    byte[] header = new byte[9]; // func + seq2 + checksum2 + len4
                    input.readFully(header);
                    int function = header[0] & 0xFF;
                    int length = le32(header, 5);
                    if (length < 0 || length > 1_000_000) {
                        listener.log("凯越：视频帧长度异常 " + length + "，停止接收");
                        break;
                    }
                    byte[] payload = new byte[length];
                    input.readFully(payload);
                    if (function == 0x0F) logHeartbeat(payload);
                }
            } catch (IOException e) {
                if (!stopped) listener.log("凯越：11111 接收结束（" + shortMessage(e) + "）");
            } finally {
                videoReady = false;
            }
        }, "kove-video");
        thread.setDaemon(true);
        thread.start();
    }

    private void startControlReader(Socket socket) {
        Thread thread = new Thread(() -> {
            try (DataInputStream input = new DataInputStream(new BufferedInputStream(socket.getInputStream()))) {
                while (!stopped) {
                    int first = input.read();
                    if (first < 0) break;
                    if (first != 'E') continue;
                    int second = input.read();
                    if (second < 0) break;
                    if (second != 'Y') continue;
                    byte[] header = new byte[8];
                    input.readFully(header);
                    int jsonLength = be32(header, 0);
                    int binaryLength = be32(header, 4);
                    if (jsonLength < 0 || jsonLength > 200_000 || binaryLength < 0 || binaryLength > 200_000) {
                        listener.log("凯越：控制帧长度异常，停止接收");
                        break;
                    }
                    byte[] json = new byte[jsonLength];
                    input.readFully(json);
                    if (binaryLength > 0) input.skipNBytes(binaryLength);
                    listener.log("凯越：控制 " + truncate(new String(json, StandardCharsets.UTF_8), 180));
                }
            } catch (IOException e) {
                if (!stopped) listener.log("凯越：11113 接收结束（" + shortMessage(e) + "）");
            } finally {
                controlReady = false;
            }
        }, "kove-control");
        thread.setDaemon(true);
        thread.start();
    }

    private void handleOk(byte[] rest) {
        // rest = 'K' + 11 字节：portraitW u16, portraitH u16, landscapeW u16, landscapeH u16, fps u8, bitrate u16
        if (rest.length < 12) return;
        int width = u16le(rest, 1);
        int height = u16le(rest, 3);
        int fps = rest[9] & 0xFF;
        int bitrate = u16le(rest, 10);
        boolean first;
        synchronized (this) {
            first = !videoReady;
            videoReady = true;
        }
        if (first) {
            listener.log("凯越：车机 OK " + width + "×" + height + " @" + fps + "fps " + bitrate + "kbps，开始推流");
            keyframeWanted = true;
            try {
                sendFrame(0x06, whPayload(profile.height(), profile.width()));
            } catch (IOException e) {
                listener.log("凯越：发送 WIDTH_HEIGHT 失败（" + shortMessage(e) + "）");
            }
        }
    }

    private void logHeartbeat(byte[] payload) {
        long now = System.currentTimeMillis();
        if (now - lastHeartbeatLog < 10_000) return;
        lastHeartbeatLog = now;
        listener.log("凯越：心跳 " + truncate(new String(payload, StandardCharsets.UTF_8), 120));
    }

    synchronized void sendAvc(byte[] data, long timestamp, boolean key) throws IOException {
        if (!videoReady || videoOut == null) return;
        int stamp = (int) (timestamp & 0xFFFFFFFFL);
        ByteArrayOutputStream payload = new ByteArrayOutputStream(4 + data.length);
        payload.write(stamp & 0xFF);
        payload.write((stamp >> 8) & 0xFF);
        payload.write((stamp >> 16) & 0xFF);
        payload.write((stamp >> 24) & 0xFF);
        payload.write(data);
        sendFrame(0x00, payload.toByteArray());
        videoFrames++;
        if (videoFrames % 30 == 0) sendFrame(0x06, whPayload(profile.height(), profile.width()));
    }

    /** MirrorSession 每轮检查一次；收到车机 OK 后立即请求一个关键帧。 */
    boolean takeKeyframeRequest() {
        if (!keyframeWanted) return false;
        keyframeWanted = false;
        return true;
    }

    private void updateWeather(JSONObject data) {
        if (stopped) return;
        latestWeather = data;
        synchronized (this) {
            try {
                if (!controlReady || controlOut == null) reconnectControl();
                sendControl(weatherJson(data));
            } catch (IOException first) {
                try {
                    reconnectControl();
                    sendControl(weatherJson(data));
                } catch (IOException second) {
                    listener.log("凯越：天气发送失败（" + shortMessage(second) + "），下次刷新重试");
                }
            }
        }
    }

    private static String weatherJson(JSONObject data) {
        JSONObject object = new JSONObject();
        try {
            object.put("fun", "weather");
            object.put("data", data);
        } catch (Exception ignored) {}
        return object.toString();
    }

    private void reconnectControl() throws IOException {
        if (stopped) throw new IOException("已停止");
        closeQuietly(control);
        controlReady = false;
        controlOut = null;
        Socket socket = connect(CONTROL_PORT);
        control = socket;
        controlOut = new DataOutputStream(new BufferedOutputStream(socket.getOutputStream()));
        controlReady = true;
        startControlReader(socket);
        sendControl("{\"fun\":\"activate\",\"type\":\"1\"}");
        if (latestWeather != null) sendControl(weatherJson(latestWeather));
    }

    private synchronized void sendControl(String json) throws IOException {
        DataOutputStream out = controlOut;
        if (out == null) throw new IOException("控制通道未连接");
        byte[] bytes = json.getBytes(StandardCharsets.UTF_8);
        out.write('E');
        out.write('Y');
        writeBe32(out, bytes.length);
        writeBe32(out, 0);
        out.write(bytes);
        out.flush();
    }

    private synchronized void sendFrame(int function, byte[] payload) throws IOException {
        DataOutputStream out = videoOut;
        if (out == null) return;
        out.write(MAGIC);
        out.write(function);
        writeLe16(out, sequence++ & 0xFFFF);
        writeLe16(out, 0);
        writeLe32(out, payload.length);
        out.write(payload);
        out.flush();
    }

    private static byte[] whPayload(int width, int height) {
        return new byte[]{
                (byte) (width & 0xFF), (byte) ((width >> 8) & 0xFF),
                (byte) (height & 0xFF), (byte) ((height >> 8) & 0xFF)
        };
    }

    private static int le32(byte[] data, int offset) {
        return (data[offset] & 0xFF) | ((data[offset + 1] & 0xFF) << 8)
                | ((data[offset + 2] & 0xFF) << 16) | ((data[offset + 3] & 0xFF) << 24);
    }

    private static int be32(byte[] data, int offset) {
        return ((data[offset] & 0xFF) << 24) | ((data[offset + 1] & 0xFF) << 16)
                | ((data[offset + 2] & 0xFF) << 8) | (data[offset + 3] & 0xFF);
    }

    private static int u16le(byte[] data, int offset) {
        return (data[offset] & 0xFF) | ((data[offset + 1] & 0xFF) << 8);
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

    private static String truncate(String text, int limit) {
        return text.length() <= limit ? text : text.substring(0, limit) + "…";
    }

    private static String shortMessage(Exception error) {
        String message = error.getMessage();
        return error.getClass().getSimpleName() + (message == null ? "" : " / " + message);
    }

    private static void closeQuietly(Closeable closeable) {
        if (closeable == null) return;
        try { closeable.close(); } catch (IOException ignored) {}
    }

    void stop() {
        stopped = true;
        if (weather != null) { weather.stop(); weather = null; }
        // 先关闭 socket，才能唤醒阻塞在读上的接收线程。
        closeQuietly(video);
        closeQuietly(control);
        closeQuietly(videoOut);
        closeQuietly(controlOut);
        video = null; control = null;
        videoOut = null; controlOut = null;
        videoReady = false; controlReady = false;
    }
}
