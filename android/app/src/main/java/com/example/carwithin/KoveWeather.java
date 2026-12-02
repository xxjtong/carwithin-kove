package com.example.carwithin;

import android.Manifest;
import android.content.Context;
import android.content.pm.PackageManager;
import android.location.Location;
import android.location.LocationListener;
import android.location.LocationManager;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import java.io.*;
import java.net.*;
import java.nio.charset.StandardCharsets;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.TimeUnit;
import org.json.JSONArray;
import org.json.JSONObject;

/** 凯越仪表天气/海拔：定位 + Open-Meteo，每 10 秒通过 11113 发送。 */
final class KoveWeather {
    interface Sink { void send(JSONObject data) throws Exception; }

    private final Context context;
    private final Sink sink;
    private final Handler main = new Handler(Looper.getMainLooper());
    private final ScheduledExecutorService worker = Executors.newSingleThreadScheduledExecutor();
    private Location location;
    private JSONObject cached;
    private volatile boolean stopped;
    private long lastFetch;

    KoveWeather(Context context, Sink sink) {
        this.context = context.getApplicationContext();
        this.sink = sink;
    }

    void start() {
        if (context.checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) != PackageManager.PERMISSION_GRANTED) {
            return;
        }
        LocationManager manager = (LocationManager) context.getSystemService(Context.LOCATION_SERVICE);
        if (manager == null) return;
        LocationListener listener = new LocationListener() {
            @Override public void onLocationChanged(Location next) { location = next; }
            @Override public void onStatusChanged(String provider, int status, Bundle extras) {}
            @Override public void onProviderEnabled(String provider) {}
            @Override public void onProviderDisabled(String provider) {}
        };
        try {
            Location last = manager.getLastKnownLocation(LocationManager.GPS_PROVIDER);
            if (last == null) last = manager.getLastKnownLocation(LocationManager.NETWORK_PROVIDER);
            if (last != null) location = last;
            manager.requestLocationUpdates(LocationManager.GPS_PROVIDER, 60_000, 0, listener, Looper.getMainLooper());
            manager.requestLocationUpdates(LocationManager.NETWORK_PROVIDER, 60_000, 0, listener, Looper.getMainLooper());
        } catch (SecurityException ignored) {
            return;
        }
        worker.scheduleWithFixedDelay(this::tick, 2, 10, TimeUnit.SECONDS);
    }

    private void tick() {
        if (stopped) return;
        Location current = location;
        if (current != null && System.currentTimeMillis() - lastFetch > 60_000) {
            lastFetch = System.currentTimeMillis();
            fetch(current);
        }
        JSONObject data = cached;
        if (data == null) data = new JSONObject();
        try {
            if (current != null) data.put("altitude", String.valueOf(Math.round(current.getAltitude())));
            if (data.length() > 0) sink.send(data);
        } catch (Exception ignored) {}
    }

    private void fetch(Location current) {
        worker.execute(() -> {
            try {
                String url = "https://api.open-meteo.com/v1/forecast?latitude="
                        + current.getLatitude() + "&longitude=" + current.getLongitude()
                        + "&current=temperature_2m,relative_humidity_2m,weather_code,wind_speed_10m,wind_direction_10m"
                        + "&daily=temperature_2m_max,temperature_2m_min,sunrise,sunset,uv_index_max&timezone=auto";
                HttpURLConnection connection = (HttpURLConnection) new URL(url).openConnection();
                connection.setConnectTimeout(8000);
                connection.setReadTimeout(8000);
                try (InputStream input = connection.getInputStream()) {
                    String text = new String(input.readAllBytes(), StandardCharsets.UTF_8);
                    JSONObject root = new JSONObject(text);
                    JSONObject now = root.optJSONObject("current");
                    JSONObject day = root.optJSONObject("daily");
                    JSONObject data = new JSONObject();
                    if (now != null) {
                        data.put("currentTemp", String.valueOf(Math.round(now.optDouble("temperature_2m"))));
                        data.put("humidity", String.valueOf(Math.round(now.optDouble("relative_humidity_2m"))));
                        data.put("code", String.valueOf(now.optInt("weather_code")));
                        data.put("weather", weatherText(now.optInt("weather_code")));
                        data.put("wind", Math.round(now.optDouble("wind_direction_10m")) + "° "
                                + Math.round(now.optDouble("wind_speed_10m")) + "km/h");
                    }
                    if (day != null) {
                        JSONArray high = day.optJSONArray("temperature_2m_max");
                        JSONArray low = day.optJSONArray("temperature_2m_min");
                        JSONArray sunrise = day.optJSONArray("sunrise");
                        JSONArray sunset = day.optJSONArray("sunset");
                        JSONArray uv = day.optJSONArray("uv_index_max");
                        if (high != null && high.length() > 0) data.put("highTemp", String.valueOf(Math.round(high.optDouble(0))));
                        if (low != null && low.length() > 0) data.put("lowTemp", String.valueOf(Math.round(low.optDouble(0))));
                        if (sunrise != null && sunrise.length() > 0) data.put("sunrise", String.valueOf(sunrise.optString(0)).substring(Math.max(0, sunrise.optString(0).length() - 5)));
                        if (sunset != null && sunset.length() > 0) data.put("sunset", String.valueOf(sunset.optString(0)).substring(Math.max(0, sunset.optString(0).length() - 5)));
                        if (uv != null && uv.length() > 0) data.put("uv", String.valueOf(Math.round(uv.optDouble(0))));
                    }
                    data.put("altitude", String.valueOf(Math.round(current.getAltitude())));
                    main.post(() -> cached = data);
                }
            } catch (Exception ignored) {}
        });
    }

    private static String weatherText(int code) {
        if (code == 0) return "晴";
        if (code <= 2) return "多云";
        if (code == 3) return "阴";
        if (code == 45 || code == 48) return "雾";
        if (code >= 51 && code <= 57) return "毛毛雨";
        if (code >= 61 && code <= 67) return "雨";
        if (code >= 71 && code <= 77) return "雪";
        if (code >= 80 && code <= 82) return "阵雨";
        if (code >= 85 && code <= 86) return "阵雪";
        if (code >= 95) return "雷雨";
        return "多云";
    }

    void stop() {
        stopped = true;
        worker.shutdownNow();
    }
}
