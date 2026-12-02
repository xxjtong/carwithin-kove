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
import java.text.SimpleDateFormat;
import java.util.Date;
import java.util.Locale;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.TimeUnit;
import org.json.JSONArray;
import org.json.JSONObject;

/**
 * 凯越仪表天气/海拔：定位 + Open-Meteo，每 10 秒通过 11113 发送。
 * 字段与 iOS 定制版 KoveWeatherProvider 对齐（pubDate / 默认值 / 55 秒刷新）。
 */
final class KoveWeather {
    interface Sink { void send(JSONObject data) throws Exception; }
    interface Log { void log(String message); }

    private final Context context;
    private final Sink sink;
    private final Log log;
    private final Handler main = new Handler(Looper.getMainLooper());
    private final ScheduledExecutorService worker = Executors.newSingleThreadScheduledExecutor();
    private volatile Location location;
    private volatile float altitude = Float.NaN;
    private volatile JSONObject cached;
    private volatile boolean stopped;
    private volatile boolean fetching;
    private long lastFetch;

    KoveWeather(Context context, Sink sink, Log log) {
        this.context = context.getApplicationContext();
        this.sink = sink;
        this.log = log;
    }

    boolean start() {
        if (context.checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) != PackageManager.PERMISSION_GRANTED) {
            log.log("凯越：未授予精确定位权限，天气/海拔不会下发");
            return false;
        }
        LocationManager manager = (LocationManager) context.getSystemService(Context.LOCATION_SERVICE);
        if (manager == null) return false;
        LocationListener listener = new LocationListener() {
            @Override public void onLocationChanged(Location next) {
                location = next;
                rememberAltitude(next);
            }
            @Override public void onStatusChanged(String provider, int status, Bundle extras) {}
            @Override public void onProviderEnabled(String provider) {}
            @Override public void onProviderDisabled(String provider) {}
        };
        try {
            Location last = manager.getLastKnownLocation(LocationManager.GPS_PROVIDER);
            if (last == null) last = manager.getLastKnownLocation(LocationManager.NETWORK_PROVIDER);
            if (last != null) {
                location = last;
                rememberAltitude(last);
            }
            manager.requestLocationUpdates(LocationManager.GPS_PROVIDER, 60_000, 0, listener, Looper.getMainLooper());
            manager.requestLocationUpdates(LocationManager.NETWORK_PROVIDER, 60_000, 0, listener, Looper.getMainLooper());
        } catch (SecurityException error) {
            log.log("凯越：定位权限不可用，天气/海拔不会下发");
            return false;
        }
        if (location == null) log.log("凯越：天气已启动，等待定位");
        else log.log("凯越：天气已启动，已有定位");
        worker.scheduleWithFixedDelay(this::tick, 2, 10, TimeUnit.SECONDS);
        worker.execute(() -> refresh(true));
        return true;
    }

    /** 网络定位常带 altitude=0；只接受有效值，且 GPS 海拔优先。 */
    private void rememberAltitude(Location next) {
        if (next == null || !next.hasAltitude()) return;
        double value = next.getAltitude();
        if (Double.isNaN(value) || Math.abs(value) < 0.5) return;
        boolean gps = LocationManager.GPS_PROVIDER.equals(next.getProvider());
        if (gps || Float.isNaN(altitude)) altitude = (float) value;
    }

    private void tick() {
        if (stopped) return;
        Location current = location;
        JSONObject data = cached;
        if (data == null) data = new JSONObject();
        try {
            if (!Float.isNaN(altitude)) data.put("altitude", String.valueOf(Math.round(altitude)));
            if (data.length() > 0) sink.send(data);
        } catch (Exception ignored) {}
        if (current != null && System.currentTimeMillis() - lastFetch > 55_000 && !fetching) {
            refresh(false);
        }
    }

    private void refresh(boolean force) {
        Location current = location;
        if (current == null || fetching) return;
        if (!force && System.currentTimeMillis() - lastFetch < 55_000) return;
        fetching = true;
        lastFetch = System.currentTimeMillis();
        worker.execute(() -> fetch(current));
    }

    private void fetch(Location current) {
        JSONObject data = null;
        try {
            String url = "https://api.open-meteo.com/v1/forecast?latitude="
                    + String.format(Locale.US, "%.4f", current.getLatitude())
                    + "&longitude=" + String.format(Locale.US, "%.4f", current.getLongitude())
                    + "&current=temperature_2m,relative_humidity_2m,is_day,weather_code,pressure_msl,wind_speed_10m,wind_direction_10m,visibility"
                    + "&daily=weather_code,temperature_2m_max,temperature_2m_min,sunrise,sunset,uv_index_max&timezone=auto";
            HttpURLConnection connection = (HttpURLConnection) new URL(url).openConnection();
            connection.setConnectTimeout(12000);
            connection.setReadTimeout(12000);
            try (InputStream input = connection.getInputStream()) {
                String text = new String(input.readAllBytes(), StandardCharsets.UTF_8);
                JSONObject root = new JSONObject(text);
                data = buildWeather(root.optJSONObject("current"), root.optJSONObject("daily"));
            }
        } catch (Exception error) {
            // 失败后 10 秒内重试，而不是等满 55 秒。
            lastFetch = 0;
            log.log("凯越：天气拉取失败（" + error.getClass().getSimpleName() + "），沿用上次数据");
            try {
                data = cached != null ? new JSONObject(cached.toString()) : placeholderWeather();
            } catch (Exception ignored) {
                data = new JSONObject();
            }
        }
        if (data == null) data = new JSONObject();
        try {
            if (!data.has("currentTemp")) data.put("currentTemp", "20");
            if (!data.has("weather")) data.put("weather", "晴");
            if (!data.has("code")) data.put("code", "32");
            if (!data.has("forecastList")) data.put("forecastList", placeholderForecast());
            if (!Float.isNaN(altitude)) data.put("altitude", String.valueOf(Math.round(altitude)));
            if (!data.has("pubDate")) data.put("pubDate", pubDate());
        } catch (Exception ignored) {}
        cached = data;
        fetching = false;
        if (data.has("currentTemp")) {
            log.log("凯越：天气 " + data.optString("currentTemp") + "℃ " + data.optString("weather")
                    + " code=" + data.optString("code")
                    + (Float.isNaN(altitude) ? "" : " 海拔 " + Math.round(altitude) + "m"));
        }
        try {
            sink.send(data);
        } catch (Exception ignored) {}
    }

    /** 按 iOS 版本输出 TWC 图标码、详细天气、风级、UV 与 7 天预报。 */
    private static JSONObject buildWeather(JSONObject now, JSONObject day) throws Exception {
        JSONObject data = new JSONObject();
        if (now != null) {
            int wmo = now.optInt("weather_code", 0);
            boolean isDay = now.optInt("is_day", 1) == 1;
            data.put("code", String.valueOf(twcCode(wmo, isDay)));
            data.put("weather", weatherText(wmo));
            if (now.has("temperature_2m")) data.put("currentTemp", String.valueOf(Math.round(now.optDouble("temperature_2m"))));
            if (now.has("relative_humidity_2m")) data.put("humidity", String.valueOf(Math.round(now.optDouble("relative_humidity_2m"))));
            if (now.has("pressure_msl")) data.put("pressure", String.valueOf(Math.round(now.optDouble("pressure_msl"))));
            if (now.has("visibility")) data.put("visibility", String.valueOf(Math.round(now.optDouble("visibility") / 1000.0)));
            if (now.has("wind_speed_10m") && now.has("wind_direction_10m")) {
                data.put("wind", windText(now.optDouble("wind_speed_10m"), now.optDouble("wind_direction_10m")));
            }
        }
        if (day != null) {
            JSONArray high = day.optJSONArray("temperature_2m_max");
            JSONArray low = day.optJSONArray("temperature_2m_min");
            JSONArray sunrise = day.optJSONArray("sunrise");
            JSONArray sunset = day.optJSONArray("sunset");
            JSONArray uv = day.optJSONArray("uv_index_max");
            if (high != null && high.length() > 0) data.put("highTemp", String.valueOf(Math.round(high.optDouble(0))));
            if (low != null && low.length() > 0) data.put("lowTemp", String.valueOf(Math.round(low.optDouble(0))));
            if (sunrise != null && sunrise.length() > 0) data.put("sunrise", tail(sunrise.optString(0)));
            if (sunset != null && sunset.length() > 0) data.put("sunset", tail(sunset.optString(0)));
            if (uv != null && uv.length() > 0) data.put("uv", uvText(uv.optDouble(0)));
            data.put("forecastList", forecastList(day));
        }
        data.put("pubDate", pubDate());
        return data;
    }

    private static JSONArray forecastList(JSONObject day) throws Exception {
        JSONArray list = new JSONArray();
        JSONArray dates = day.optJSONArray("time");
        JSONArray codes = day.optJSONArray("weather_code");
        JSONArray highs = day.optJSONArray("temperature_2m_max");
        JSONArray lows = day.optJSONArray("temperature_2m_min");
        int count = dates == null ? 0 : dates.length();
        for (int i = 0; i < Math.min(7, count); i++) {
            String date = dates.optString(i);
            int wmo = codes != null && i < codes.length() ? codes.optInt(i) : 0;
            int code = twcCode(wmo, true);
            JSONObject item = new JSONObject();
            item.put("code", String.valueOf(code));
            item.put("day", weekday(date));
            item.put("date", date);
            item.put("text", twcText(code));
            item.put("weather", weatherText(wmo));
            item.put("low", lows != null && i < lows.length() ? String.valueOf(Math.round(lows.optDouble(i))) : "--");
            item.put("high", highs != null && i < highs.length() ? String.valueOf(Math.round(highs.optDouble(i))) : "--");
            list.put(item);
        }
        return list;
    }

    private static JSONArray placeholderForecast() throws Exception {
        JSONArray list = new JSONArray();
        String today = new SimpleDateFormat("yyyy-MM-dd", Locale.CHINA).format(new Date());
        JSONObject item = new JSONObject();
        item.put("code", "32");
        item.put("day", weekday(today));
        item.put("date", today);
        item.put("text", twcText(32));
        item.put("weather", "晴");
        item.put("low", "10");
        item.put("high", "20");
        list.put(item);
        return list;
    }

    private static JSONObject placeholderWeather() throws Exception {
        JSONObject data = new JSONObject();
        data.put("code", "32");
        data.put("weather", "晴");
        data.put("currentTemp", "20");
        data.put("highTemp", "20");
        data.put("lowTemp", "10");
        data.put("humidity", "50");
        data.put("pressure", "1013");
        data.put("visibility", "10");
        data.put("wind", "南风 1级");
        data.put("uv", "弱");
        data.put("sunrise", "07:00");
        data.put("sunset", "18:00");
        data.put("forecastList", placeholderForecast());
        data.put("pubDate", pubDate());
        return data;
    }

    /** Open-Meteo 是 WMO 码；车机按 TWC 图标码选图标（晴=32/31，多云=30/29）。 */
    private static int twcCode(int wmo, boolean isDay) {
        switch (wmo) {
            case 0: return isDay ? 32 : 31;
            case 1: return isDay ? 34 : 33;
            case 2: return isDay ? 30 : 29;
            case 3: return 26;
            case 45: case 48: return 20;
            case 51: case 53: case 55: return 9;
            case 56: case 57: return 8;
            case 61: return 11;
            case 63: return 12;
            case 65: return 40;
            case 66: case 67: return 10;
            case 71: return 14;
            case 73: return 16;
            case 75: return 42;
            case 77: return 13;
            case 80: return 39;
            case 81: return 12;
            case 82: return 40;
            case 85: return 41;
            case 86: return 42;
            case 95: return 4;
            case 96: case 99: return 35;
            default: return 44;
        }
    }

    private static String twcText(int code) {
        switch (code) {
            case 32: return "Sunny";
            case 34: case 33: return "Fair";
            case 30: case 29: return "Partly Cloudy";
            case 26: case 27: return "Cloudy";
            case 20: return "Fog";
            case 9: return "Drizzle";
            case 8: return "Freezing Drizzle";
            case 11: return "Light Rain";
            case 12: return "Rain";
            case 40: return "Heavy Rain";
            case 10: return "Freezing Rain";
            case 14: return "Light Snow";
            case 16: return "Snow";
            case 42: return "Heavy Snow";
            case 13: return "Flurries";
            case 39: return "Scattered Showers";
            case 41: return "Scattered Snow Showers";
            case 4: return "Thunderstorms";
            case 35: return "Mixed Rain and Hail";
            case 31: return "Clear";
            default: return "Not Available";
        }
    }

    private static String windText(double speed, double direction) {
        String[] names = {"北风", "东北风", "东风", "东南风", "南风", "西南风", "西风", "西北风"};
        double normalized = ((direction % 360) + 360) % 360;
        int index = (int) ((normalized + 22.5) / 45) % 8;
        return names[index] + " " + beaufort(speed) + "级";
    }

    private static int beaufort(double kmh) {
        double[] limits = {1, 6, 12, 20, 29, 39, 50, 62, 75, 89, 103, 118};
        for (int level = 0; level < limits.length; level++) if (kmh < limits[level]) return level;
        return 12;
    }

    private static String uvText(double uv) {
        int value = (int) Math.round(uv);
        if (value <= 2) return "弱";
        if (value <= 5) return "中等";
        if (value <= 7) return "强";
        if (value <= 10) return "很强";
        return "极强";
    }

    private static String weekday(String ymd) {
        try {
            Date date = new SimpleDateFormat("yyyy-MM-dd", Locale.US).parse(ymd);
            return date == null ? "" : new SimpleDateFormat("EEEE", Locale.CHINA).format(date);
        } catch (Exception error) {
            return "";
        }
    }

    private static JSONObject pubDate() {
        Date now = new Date();
        SimpleDateFormat date = new SimpleDateFormat("yyyy-MM-dd", Locale.CHINA);
        SimpleDateFormat time = new SimpleDateFormat("HH:mm", Locale.CHINA);
        SimpleDateFormat week = new SimpleDateFormat("EEEE", Locale.CHINA);
        JSONObject object = new JSONObject();
        try {
            object.put("date", date.format(now));
            object.put("time", time.format(now));
            object.put("week", week.format(now));
        } catch (Exception ignored) {}
        return object;
    }

    private static String tail(String value) {
        return value.length() <= 5 ? value : value.substring(value.length() - 5);
    }

    private static String weatherText(int code) {
        switch (code) {
            case 0: return "晴";
            case 1: case 2: return "多云";
            case 3: return "阴";
            case 45: case 48: return "雾";
            case 51: case 53: case 55: return "毛毛雨";
            case 56: case 57: return "冻毛毛雨";
            case 61: return "小雨";
            case 63: return "中雨";
            case 65: return "大雨";
            case 66: case 67: return "冻雨";
            case 71: return "小雪";
            case 73: return "中雪";
            case 75: return "大雪";
            case 77: return "米雪";
            case 80: return "阵雨";
            case 81: return "强阵雨";
            case 82: return "暴雨";
            case 85: case 86: return "阵雪";
            case 95: return "雷阵雨";
            case 96: case 99: return "雷阵雨伴冰雹";
            default: return "多云";
        }
    }

    void stop() {
        stopped = true;
        worker.shutdownNow();
    }
}
