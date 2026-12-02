package com.example.carwithin;

/** 凯越 800X 定制的持久化键与默认值（SharedPreferences: projection）。 */
final class KoveSettings {
    static final String CANVAS_WIDTH = "kove_canvas_w";
    static final String CANVAS_HEIGHT = "kove_canvas_h";
    static final String WEATHER = "kove_weather";
    static final String AUTO_START = "kove_auto_start";
    static final String AUTO_STOP = "kove_auto_stop";
    static final String HOST = "kove_host";

    static final int DEFAULT_WIDTH = 592;
    static final int DEFAULT_HEIGHT = 770;
    static final int MIN_SIZE = 320;
    static final int MAX_SIZE = 1200;
    static final String DEFAULT_HOST = "192.168.13.1";

    private KoveSettings() {}
}
