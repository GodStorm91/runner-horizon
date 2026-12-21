import Toybox.Activity;
import Toybox.ActivityMonitor;
import Toybox.Application;
import Toybox.Complications;
import Toybox.Graphics;
import Toybox.Lang;
import Toybox.Math;
import Toybox.Position;
import Toybox.SensorHistory;
import Toybox.System;
import Toybox.Time;
import Toybox.Time.Gregorian;
import Toybox.WatchUi;
import Toybox.Weather;

// Runner Horizon V6.8 – Sky. Sky/ground split at y=280 (454 coords, scaled by s),
// sun/moon dot travels r=190 arc over horizon, week arc r=212 at bottom.
// Catppuccin Latte day / Frappé night by sunrise/sunset (Weather API, Koshigaya
// coords, NOAA fallback). Mauve only: sun/moon dot + week progress (+ low battery).
const DEBUG_CASE = -1; // -1 off; 0..9 override time/data (see applyDebug)
class KhanhWatchFaceView extends WatchUi.WatchFace {
    private var _fonts as Dictionary = {};
    private var _ovT as Number = -1;
    private var _ovHour as Number = -1;
    private var _ovMin as Number = 0;
    private var _ovHr as Object? = null;
    private var _ovBody as Object? = null;
    private var _ovWeekKm as Float = -1.0;
    private var _ovDayTheme as Number = -1;
    private var _awake as Boolean = true;
    private var _types as Array<Complications.Type> = [
        Complications.COMPLICATION_TYPE_BODY_BATTERY,
        Complications.COMPLICATION_TYPE_RECOVERY_TIME,
        Complications.COMPLICATION_TYPE_SLEEP_SCORE,
        Complications.COMPLICATION_TYPE_WEEKLY_RUN_DISTANCE
    ];
    // Cached solar data, recomputed once per day
    private var _solarDay as Number = -1;
    private var _rise as Number = 0;      // epoch sec, today sunrise
    private var _set as Number = 0;       // epoch sec, today sunset
    private var _riseTom as Number = 0;   // tomorrow sunrise
    private var _setYest as Number = 0;   // yesterday sunset
    // Weather cache (V6.4): refresh on observationTime change or every 5 min
    private var _wxAt as Number = 0;          // last fetch epoch
    private var _wxObs as Number = -1;        // observationTime epoch, -1 = none
    private var _wxTemp as Float? = null;     // °C
    private var _wxFeel as Float? = null;     // °C
    private var _wxRh as Number? = null;      // %
    private var _wxFc as Array = [];          // [ [epoch, precipChance], ... ]
    private var _wxHigh as Float? = null;
    private var _wxLow as Float? = null;

    function initialize() {
        WatchFace.initialize();
        for (var i = 0; i < _types.size(); i++) {
            Complications.subscribeToUpdates(new Complications.Id(_types[i]));
        }
        Complications.registerComplicationChangeCallback(method(:onComplicationChange));
    }
    function onComplicationChange(id as Complications.Id) as Void { WatchUi.requestUpdate(); }
    function onEnterSleep() as Void { _awake = false; WatchUi.requestUpdate(); }
    function onExitSleep() as Void { _awake = true; WatchUi.requestUpdate(); }

    private function compVal(t as Complications.Type) as Object? {
        try {
            var c = Complications.getComplication(new Complications.Id(t));
            return (c == null) ? null : c.value;
        } catch (e) { return null; }
    }
    private function isNum(v as Object?) as Boolean {
        return v instanceof Lang.Number || v instanceof Lang.Float || v instanceof Lang.Double;
    }
    private function fmtInt(v as Object?) as String {
        if (v == null) { return "--"; }
        return isNum(v) ? (v as Lang.Numeric).toNumber().toString() : "--";
    }
    // Pick largest candidate font fitting height/ascent/width budgets (454 coords).
    // fenix9 NUMBER_HOT is ~100px+ tall, far bigger than spec assumed.
    private function pickFont(dc as Graphics.Dc, candidates as Array<Graphics.FontType>,
            sample as String, maxH as Float, maxAscent as Float, maxW as Float,
            s as Float) as Graphics.FontType {
        for (var i = 0; i < candidates.size(); i++) {
            var fnt = candidates[i];
            var h = Graphics.getFontHeight(fnt);
            var ascent = h - Graphics.getFontDescent(fnt);
            if (h <= maxH * s && ascent <= maxAscent * s
                    && dc.getTextWidthInPixels(sample, fnt) <= maxW * s) {
                return fnt;
            }
        }
        return candidates[candidates.size() - 1];
    }
    // Vector fonts created once in onLayout and cached; onUpdate only looks up.
    function onLayout(dc as Graphics.Dc) as Void {
        var s = dc.getWidth().toFloat() / 454.0;
        // V6.8: getVectorFont :size is the line height (~1.17 em), so caps are
        // ~0.61*size. Text sizes bumped ~10% (labels 22, values 36, week 52).
        var sizes = [18,20,22,32,36,48,52,60,64,68,72,76,80,84,88,92,96,100,104,108,112];
        for (var i = 0; i < sizes.size(); i++) {
            var px = (sizes[i] * s).toNumber();
            try {
                var vf = Graphics.getVectorFont({:face => ["RobotoCondensedRegular","RobotoRegular"], :size => px});
                if (vf != null) { _fonts[px] = vf; }
            } catch (e) {}
        }
    }
    private function vfont(size as Number, fallback as Graphics.FontType) as Graphics.FontType {
        var vf = _fonts[size];
        return (vf != null) ? vf as Graphics.FontType : fallback;
    }
    // DEBUG_CASE overrides (only when const >= 0)
    private function applyDebug() as Void {
        _ovT = -1; _ovHour = -1; _ovHr = null; _ovBody = null;
        _ovWeekKm = -1.0; _ovDayTheme = -1;
        if (DEBUG_CASE < 0) { return; }
        if (DEBUG_CASE == 0) { _ovT = _rise + 240; _ovHour = 6; _ovMin = 50; }
        else if (DEBUG_CASE == 1) { _ovT = (_rise + _set) / 2; _ovHour = 11; _ovMin = 52; }
        else if (DEBUG_CASE == 2) { _ovT = _set - 3 * 3600; _ovHour = 13; _ovMin = 30;
            _wxTemp = 5.0; _wxFeel = 2.0; _wxRh = 80; _wxObs = _ovT;
            _wxFc = [[_ovT + 1800, 10], [_ovT + 5400, 40], [_ovT + 9000, 80], [_set - 300, 80]]; }
        else if (DEBUG_CASE == 3) { _ovT = _set + 3 * 3600; _ovHour = 19; _ovMin = 30; }
        else if (DEBUG_CASE == 4) { _ovT = _rise - 4 * 3600; _ovHour = 3; _ovMin = 0; }
        else if (DEBUG_CASE == 5) { _ovT = _set + 3 * 3600; _ovHour = 19; _ovMin = 30; _awake = false; }
        else if (DEBUG_CASE == 6) { _wxTemp = null; _wxObs = -1; _wxFc = []; }
        else if (DEBUG_CASE == 7) { _ovHr = -1; _ovBody = 5; }
        else if (DEBUG_CASE == 8) { _ovWeekKm = 52.0; }
        else if (DEBUG_CASE == 9) { _ovDayTheme = 1; _ovT = (_rise + _set) / 2; _ovHour = 11; _ovMin = 52; }
    }
    private function fHeight(f as Graphics.FontType) as Number { return Graphics.getFontHeight(f); }
    private function polar(cx as Float, cy as Float, r as Float, deg as Float) as Array<Float> {
        var rad = deg * Math.PI / 180.0;
        return [cx + r * Math.cos(rad), cy - r * Math.sin(rad)];
    }

    // --- Solar: Weather API, NOAA fallback, cached per day ---
    private function updateSolar() as Void {
        var now = Time.now();
        var info = Gregorian.info(now, Time.FORMAT_SHORT);
        var dayKey = info.year * 10000 + info.month * 100 + info.day;
        if (dayKey == _solarDay) { return; }
        _solarDay = dayKey;
        var t = now.value();
        var ok = false;
        try {
            var loc = new Position.Location({
                :latitude => 35.89, :longitude => 139.79, :format => :degrees
            });
            var r = Weather.getSunrise(loc, now);
            var st = Weather.getSunset(loc, now);
            var rt = Weather.getSunrise(loc, new Time.Moment(t + 86400));
            var sy = Weather.getSunset(loc, new Time.Moment(t - 86400));
            if (r != null && st != null && rt != null && sy != null) {
                _rise = r.value(); _set = st.value();
                _riseTom = rt.value(); _setYest = sy.value();
                ok = true;
            }
        } catch (e) { ok = false; }
        if (!ok) { // NOAA approximation, Koshigaya, JST = UTC+9
            var midnight = t - (info.hour * 3600 + info.min * 60 + info.sec)
                + System.getClockTime().timeZoneOffset;
            // midnight epoch approx: local midnight = t - local secs + tz handled above
            var doy = dayOfYear(info.year, info.month, info.day);
            _rise = midnight + (noaaHour(doy, true) * 3600).toNumber();
            _set = midnight + (noaaHour(doy, false) * 3600).toNumber();
            _riseTom = midnight + 86400 + (noaaHour(doy + 1, true) * 3600).toNumber();
            _setYest = midnight - 86400 + (noaaHour(doy - 1, false) * 3600).toNumber();
        }
    }
    private function dayOfYear(y as Number, m as Number, d as Number) as Number {
        var days = [31,28,31,30,31,30,31,31,30,31,30,31];
        var n = d;
        for (var i = 0; i < m - 1; i++) { n += days[i]; }
        if (m > 2 && ((y % 4 == 0 && y % 100 != 0) || y % 400 == 0)) { n += 1; }
        return n;
    }
    private function noaaHour(doy as Number, sunrise as Boolean) as Float {
        var lat = 35.89; var lngHour = 139.79 / 15.0;
        var t = doy + (((sunrise ? 6.0 : 18.0) - lngHour) / 24.0);
        var mAnom = (0.9856 * t) - 3.289;
        var l = mAnom + (1.916 * Math.sin(mAnom * Math.PI / 180.0))
            + (0.020 * Math.sin(2.0 * mAnom * Math.PI / 180.0)) + 282.634;
        l = norm360(l);
        var ra = Math.atan(0.91764 * Math.tan(l * Math.PI / 180.0)) * 180.0 / Math.PI;
        ra = norm360(ra);
        ra += (Math.floor(l / 90.0) * 90.0) - (Math.floor(ra / 90.0) * 90.0);
        ra /= 15.0;
        var sinDec = 0.39782 * Math.sin(l * Math.PI / 180.0);
        var cosDec = Math.cos(Math.asin(sinDec));
        var cosH = (Math.cos(90.833 * Math.PI / 180.0)
            - (sinDec * Math.sin(lat * Math.PI / 180.0)))
            / (cosDec * Math.cos(lat * Math.PI / 180.0));
        if (cosH > 1.0) { cosH = 1.0; }
        if (cosH < -1.0) { cosH = -1.0; }
        var hDeg = Math.acos(cosH) * 180.0 / Math.PI;
        if (sunrise) { hDeg = 360.0 - hDeg; }
        var localT = (hDeg / 15.0) + ra - (0.06571 * t) - 6.622;
        var local = localT - lngHour + 9.0; // JST
        while (local < 0.0) { local += 24.0; }
        while (local >= 24.0) { local -= 24.0; }
        return local.toFloat();
    }
    private function norm360(v as Float) as Float {
        var r = v;
        while (r < 0.0) { r += 360.0; }
        while (r >= 360.0) { r -= 360.0; }
        return r;
    }
    private function fmtEpoch(epoch as Number) as String {
        var i = Gregorian.info(new Time.Moment(epoch), Time.FORMAT_SHORT);
        return i.hour.format("%02d") + ":" + i.min.format("%02d");
    }

    function onUpdate(dc as Graphics.Dc) as Void {
        if (_fonts.size() == 0) { onLayout(dc); } // V6.7: onLayout may not precede first onUpdate
        var w = dc.getWidth();
        var s = w.toFloat() / 454.0;
        var clock = System.getClockTime();
        var nowInfo = Gregorian.info(Time.now(), Time.FORMAT_MEDIUM);
        var shortInfo = Gregorian.info(Time.now(), Time.FORMAT_SHORT);
        var bat = System.getSystemStats().battery;
        updateSolar();
        applyDebug();
        var t = (_ovT >= 0) ? _ovT : Time.now().value();
        var isDay = (t >= _rise && t < _set);
        // Theme setting: 2=Auto Solar, 1=Latte, 0=Frappé (manual overrides palette+icon)
        var theme = 2;
        var tp = Application.Properties.getValue("Theme");
        if (tp != null) { theme = (tp as Lang.Number).toNumber(); }
        var visualDay = isDay;
        if (theme == 1) { visualDay = true; }
        else if (theme == 0) { visualDay = false; }
        // dayTheme: 0=Latte day (default), 1=Frappé all day (sun icon kept)
        var dayTheme = 0;
        var dtp = Application.Properties.getValue("dayTheme");
        if (dtp != null) { dayTheme = (dtp as Lang.Number).toNumber(); }
        if (_ovDayTheme >= 0) { dayTheme = _ovDayTheme; }
        var paletteDay = visualDay;
        if (theme == 2 && isDay && dayTheme == 1) { paletteDay = false; }
        var leftEpoch; var rightEpoch;
        if (isDay) { leftEpoch = _rise; rightEpoch = _set; }
        else if (t < _rise) { leftEpoch = _setYest; rightEpoch = _rise; }
        else { leftEpoch = _set; rightEpoch = _riseTom; }
        var f = 0.5;
        if (rightEpoch > leftEpoch) {
            f = (t - leftEpoch).toFloat() / (rightEpoch - leftEpoch).toFloat();
        }
        if (f < 0.0) { f = 0.0; }
        if (f > 1.0) { f = 1.0; }
        var theta = 180.0 - 180.0 * f;

        var hour = (_ovHour >= 0) ? _ovHour : clock.hour;
        var minute = (_ovHour >= 0) ? _ovMin : clock.min;
        var hour24 = hour; // V6.8: plan math needs the 24h hour, not the display hour
        var is24 = System.getDeviceSettings().is24Hour;
        if (!is24) {
            hour = hour % 12;
            if (hour == 0) { hour = 12; }
        }
        var timeStr = (is24 ? hour.format("%02d") : hour.format("%d")) + ":" + minute.format("%02d");

        var lowPower = !_awake;
        if (System has :getDisplayMode) {
            lowPower = (System.getDisplayMode() != System.DISPLAY_MODE_HIGH_POWER);
        }
        if (DEBUG_CASE == 5) { lowPower = true; } // simulator stays high power
        if (lowPower) { drawAod(dc, s, timeStr, theta, visualDay, minute); return; }

        // Palette
        var sky = paletteDay ? 0xEFF1F5 : 0x232634;
        var ground = paletteDay ? 0xDCE0E8 : 0x000000;
        var text = paletteDay ? 0x4C4F69 : 0xC6D0F5;
        var sub1 = paletteDay ? 0x5C5F77 : 0xB5BFE2;
        var sub0 = paletteDay ? 0x6C6F85 : 0xA5ADCE;
        var overlay2 = paletteDay ? 0x7C7F93 : 0x949CBB;
        var overlay0 = paletteDay ? 0x9CA0B0 : 0x737994;
        var surface0 = paletteDay ? 0xCCD0DA : 0x414559;
        var surface2 = paletteDay ? 0xACB0BE : 0x626880;
        var mauve = paletteDay ? 0x8839EF : 0xCA9EE6;
        var C = Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER;

        // 1-2. Sky, ground, horizon
        dc.setColor(sky, sky); dc.clear();
        dc.setColor(ground, ground);
        dc.fillRectangle(0, (280 * s).toNumber(), w, w - (280 * s).toNumber());
        dc.setPenWidth(1);
        dc.setColor(overlay0, Graphics.COLOR_TRANSPARENT);
        dc.drawLine((18 * s).toNumber(), (280 * s).toNumber(),
            (436 * s).toNumber(), (280 * s).toNumber());

        // 3. Horizon end labels ABOVE horizon: center y=262, size 20,
        // bottom kept >=8px above horizon y=280 (shift up if font taller)
        var labelFont = vfont((22*s).toNumber(), Graphics.FONT_XTINY);
        var lh = fHeight(labelFont);
        var labelYf = 262.0 * s;
        if (labelYf + lh / 2.0 > 272.0 * s) { labelYf = 272.0 * s - lh / 2.0; }
        var labelY = labelYf.toNumber();
        var leftLabel = fmtEpoch(leftEpoch);
        var rightLabel = fmtEpoch(rightEpoch);
        // V6.8: labels moved inward (x 70 / 384) so late-day rain dots near the
        // arc's foot stay visible and >=10px clear of the labels.
        dc.setColor(overlay2, Graphics.COLOR_TRANSPARENT);
        dc.drawText((70 * s).toNumber(), labelY, labelFont,
            leftLabel, Graphics.TEXT_JUSTIFY_LEFT | Graphics.TEXT_JUSTIFY_VCENTER);
        dc.drawText((384 * s).toNumber(), labelY, labelFont,
            rightLabel, Graphics.TEXT_JUSTIFY_RIGHT | Graphics.TEXT_JUSTIFY_VCENTER);
        // Label boxes [x0, y0, x1, y1]: forecast dots must stay >=10px clear
        var lw = dc.getTextWidthInPixels(leftLabel, labelFont);
        var rw = dc.getTextWidthInPixels(rightLabel, labelFont);
        var labelBoxes = [
            [70.0 * s, labelY - lh / 2.0, 70.0 * s + lw, labelY + lh / 2.0],
            [384.0 * s - rw, labelY - lh / 2.0, 384.0 * s, labelY + lh / 2.0]
        ];

        // 4. Sun/moon path (+ weather forecast dots replacing dotted future)
        var wxOk = updateWeather(t);
        drawSunPath(dc, s, theta, visualDay, surface2, overlay0, mauve, sky,
            wxOk, t, leftEpoch, rightEpoch, sub0, labelBoxes);
        if (wxOk) {
            // caption must keep >=10px from both labels
            drawWeatherCaption(dc, s, labelFont, labelY, text, overlay2,
                t, rightEpoch, 70.0 * s + lw + 10.0 * s, 384.0 * s - rw - 10.0 * s);
        }

        // 5. Date letterspaced + low battery
        var dateStr = Lang.format("$1$ $2$ $3$",
            [nowInfo.day_of_week, nowInfo.day, nowInfo.month]).toUpper();
        drawLetterspaced(dc, s, dateStr, bat, sub0, mauve);

        // 6. Time: cap height 150 (center190 -> 115..265, clear of date/horizon)
        var timeFont = null;
        var tSize = 112; // V6.8: +12% (still shrinks to keep dots >=10px clear)
        while (tSize >= 60) {
            var cand = vfont((tSize*s).toNumber(), Graphics.FONT_NUMBER_HOT);
            if (dc.getTextWidthInPixels(timeStr, cand) <= 290.0*s
                    && dotsClear(dc, s, cand, timeStr, wxOk, t, leftEpoch, rightEpoch, theta)) { timeFont = cand; break; }
            tSize -= 4;
        }
        if (timeFont == null) {
            timeFont = pickFont(dc,
                [Graphics.FONT_NUMBER_THAI_HOT, Graphics.FONT_NUMBER_HOT,
                 Graphics.FONT_NUMBER_MEDIUM, Graphics.FONT_NUMBER_MILD],
                timeStr, 150.0, 150.0, 290.0, s);
        }
        if (190*s + fHeight(timeFont)/2.0 > labelY - lh/2.0) {
            timeFont = vfont((80*s).toNumber(), Graphics.FONT_NUMBER_HOT);
        }
        dc.setColor(text, Graphics.COLOR_TRANSPARENT);
        dc.drawText((227 * s).toNumber(), (190 * s).toNumber(), timeFont, timeStr, C);

        drawBottom(dc, s, paletteDay, text, sub0, sub1, mauve, ground, shortInfo, hour24, minute);
    }

    // Every forecast dot >=10px from time text rect edge
    private function dotsClear(dc as Graphics.Dc, s as Float, font as Graphics.FontType,
            timeStr as String, wxOk as Boolean, t as Number,
            leftEpoch as Number, rightEpoch as Number, theta as Float) as Boolean {
        if (!wxOk || rightEpoch <= leftEpoch) { return true; }
        var halfW = dc.getTextWidthInPixels(timeStr, font) / 2.0;
        var halfH = fHeight(font) / 2.0;
        for (var i = 0; i < _wxFc.size(); i++) {
            var e = _wxFc[i] as Array;
            var fe = e[0] as Number;
            if (fe <= t || fe > rightEpoch) { continue; }
            var th = 180.0 - 180.0 * (fe - leftEpoch).toFloat() / (rightEpoch - leftEpoch).toFloat();
            var dth = th - theta; if (dth < 0) { dth = -dth; }
            if (dth < 6.0) { continue; }
            var pc = e[1] as Number;
            var dr = (pc >= 60) ? 8.0 : ((pc >= 30) ? 5.0 : 3.0);
            var p = polar(227.0*s, 280.0*s, 190.0*s, th);
            var dx = p[0] - 227.0*s; if (dx < 0) { dx = -dx; }
            var dy = p[1] - 190.0*s; if (dy < 0) { dy = -dy; }
            var ex = dx - halfW; if (ex < 0) { ex = 0.0; }
            var ey = dy - halfH; if (ey < 0) { ey = 0.0; }
            if (Math.sqrt(ex*ex + ey*ey) - dr*s < 10.0*s) { return false; }
        }
        return true;
    }
    // --- Weather (V6.4): cached, null-safe, stale >3h = no weather ---
    private function updateWeather(t as Number) as Boolean {
        // Debug weather cases keep their injected values
        if (DEBUG_CASE == 2 || DEBUG_CASE == 6) { return _wxTemp != null; }
        if (t - _wxAt < 300 && _wxAt != 0) {
            return _wxTemp != null && _wxObs > 0 && t - _wxObs <= 10800;
        }
        _wxAt = t;
        try {
            var cc = Weather.getCurrentConditions();
            if (cc == null || cc.temperature == null || cc.observationTime == null) {
                _wxTemp = null; _wxObs = -1; _wxFc = [];
                if (DEBUG_CASE >= 0) { System.println("WX none"); }
                return false;
            }
            var obs = cc.observationTime.value();
            if (obs != _wxObs || _wxTemp == null) {
                _wxObs = obs;
                _wxTemp = (cc.temperature as Lang.Numeric).toFloat();
                _wxFeel = (cc.feelsLikeTemperature == null) ? null
                    : (cc.feelsLikeTemperature as Lang.Numeric).toFloat();
                _wxRh = cc.relativeHumidity;
                _wxFc = [];
                var fc = Weather.getHourlyForecast();
                var log = "";
                if (fc != null) {
                    for (var i = 0; i < fc.size(); i++) {
                        var h = fc[i];
                        if (h != null && h.forecastTime != null
                                && h.precipitationChance != null) {
                            var fe = h.forecastTime.value();
                            _wxFc.add([fe, h.precipitationChance]);
                            if (DEBUG_CASE >= 0) {
                                var hi = Gregorian.info(h.forecastTime, Time.FORMAT_SHORT);
                                log += hi.hour + "h:" + h.precipitationChance + "% ";
                            }
                        }
                    }
                }
                _wxHigh = null; _wxLow = null;
                try {
                    var daily = Weather.getDailyForecast();
                    if (daily != null && daily.size() > 0 && daily[0] != null) {
                        if (daily[0].highTemperature != null) { _wxHigh = (daily[0].highTemperature as Lang.Numeric).toFloat(); }
                        if (daily[0].lowTemperature != null) { _wxLow = (daily[0].lowTemperature as Lang.Numeric).toFloat(); }
                    }
                } catch (e2) {}
                if (DEBUG_CASE >= 0) {
                    System.println("WX temp=" + _wxTemp + "C feel=" + _wxFeel
                        + " rh=" + _wxRh + " obs=" + obs + " fc=[" + log + "]");
                }
            }
        } catch (e) {
            _wxTemp = null; _wxObs = -1; _wxFc = [];
            return false;
        }
        return _wxTemp != null && t - _wxObs <= 10800;
    }
    private function convTemp(c as Float) as Float {
        if (System.getDeviceSettings().temperatureUnits == System.UNIT_STATUTE) {
            return c * 9.0 / 5.0 + 32.0;
        }
        return c;
    }
    private function drawWeatherCaption(dc as Graphics.Dc, s as Float,
            font as Graphics.FontType, y as Number, text as Number,
            overlay2 as Number, t as Number, rightEpoch as Number,
            minX as Float, maxX as Float) as Void {
        if (_wxTemp == null) { return; }
        var part1 = convTemp(_wxTemp).format("%.0f") + "°";
        var suffix = null;
        // a) first rainy hour in (now, right]
        for (var i = 0; i < _wxFc.size() && suffix == null; i++) {
            var e = _wxFc[i] as Array;
            if ((e[0] as Number) > t && (e[0] as Number) <= rightEpoch
                    && (e[1] as Number) >= 50) {
                var hi = Gregorian.info(new Time.Moment(e[0] as Number), Time.FORMAT_SHORT);
                suffix = "RAIN " + hi.hour + "h";
            }
        }
        // b) dew point when warm, Magnus
        if (suffix == null && _wxTemp >= 20.0 && _wxRh != null && _wxRh > 0) {
            var g = Math.ln(_wxRh / 100.0) + 17.62 * _wxTemp / (243.12 + _wxTemp);
            var td = 243.12 * g / (17.62 - g);
            suffix = "DP " + convTemp(td.toFloat()).format("%.0f") + "°";
        }
        // c) feels like, only when it differs enough
        if (suffix == null && _wxFeel != null) {
            var diff = _wxFeel - _wxTemp; if (diff < 0) { diff = -diff; }
            if (diff >= 2.0) { suffix = "FEEL " + convTemp(_wxFeel).format("%.0f") + "°"; }
        }
        // d) daily high/low
        if (suffix == null && _wxHigh != null && _wxLow != null) {
            suffix = "H" + convTemp(_wxHigh).format("%.0f") + "° L" + convTemp(_wxLow).format("%.0f") + "°";
        }
        var part2 = (suffix == null) ? "" : " · " + suffix;
        var w1 = dc.getTextWidthInPixels(part1, font);
        var w2 = dc.getTextWidthInPixels(part2, font);
        // Keep >=10px clear of the side labels: cluster must fit in [minX, maxX]
        if (part2.length() > 0
                && (227.0 * s - (w1 + w2) / 2.0 < minX
                    || 227.0 * s + (w1 + w2) / 2.0 > maxX)) {
            part2 = ""; w2 = 0;
        }
        var x = 227.0 * s - (w1 + w2) / 2.0;
        dc.setColor(text, Graphics.COLOR_TRANSPARENT);
        dc.drawText(x.toNumber(), y, font, part1,
            Graphics.TEXT_JUSTIFY_LEFT | Graphics.TEXT_JUSTIFY_VCENTER);
        if (part2.length() > 0) {
            dc.setColor(overlay2, Graphics.COLOR_TRANSPARENT);
            dc.drawText((x + w1).toNumber(), y, font, part2,
                Graphics.TEXT_JUSTIFY_LEFT | Graphics.TEXT_JUSTIFY_VCENTER);
        }
    }

    private function drawSunPath(dc as Graphics.Dc, s as Float, theta as Float,
            isDay as Boolean, pastColor as Number, dotColor as Number,
            mauve as Number, bg as Number, wxOk as Boolean, t as Number,
            leftEpoch as Number, rightEpoch as Number, sub0 as Number,
            labelBoxes as Array) as Void {
        var cx = 227.0 * s; var cy = 280.0 * s; var r = 190.0 * s;
        dc.setPenWidth(2); // passed orbit
        if (theta < 178.0) { // past portion, skip near-zero sweep
            dc.setColor(pastColor, Graphics.COLOR_TRANSPARENT);
            dc.drawArc(cx.toNumber(), cy.toNumber(), r.toNumber(),
                Graphics.ARC_CLOCKWISE, 180, theta.toNumber());
        }
        // Future: forecast dots if weather valid, else old dotted path
        var drewDots = false;
        if (wxOk && rightEpoch > leftEpoch) {
            for (var i = 0; i < _wxFc.size(); i++) {
                var e = _wxFc[i] as Array;
                var fe = e[0] as Number;
                if (fe <= t || fe > rightEpoch) { continue; }
                var th = 180.0 - 180.0 * (fe - leftEpoch).toFloat()
                    / (rightEpoch - leftEpoch).toFloat();
                var dth = th - theta; if (dth < 0) { dth = -dth; }
                if (dth < 6.0) { continue; }
                var pc = e[1] as Number;
                var dr = 3.0; var col = dotColor;
                if (pc >= 60) { dr = 8.0; col = sub0; }
                else if (pc >= 30) { dr = 5.0; }
                var p = polar(cx, cy, r, th);
                if (nearBox(p[0], p[1], dr * s, labelBoxes, 10.0 * s)) { continue; }
                dc.setColor(col, Graphics.COLOR_TRANSPARENT);
                dc.fillCircle(p[0].toNumber(), p[1].toNumber(), (dr * s).toNumber());
                drewDots = true;
            }
        }
        if (!drewDots) {
            dc.setPenWidth(3);
            dc.setColor(dotColor, Graphics.COLOR_TRANSPARENT);
            var a = theta;
            while (a > 2.0) {
                var end = a - 2.0;
                if (end < 0.0) { end = 0.0; }
                var mid = polar(cx, cy, r, (a + end) / 2.0);
                if (a - end >= 1.0 && !nearBox(mid[0], mid[1], 2.0 * s, labelBoxes, 10.0 * s)) {
                    dc.drawArc(cx.toNumber(), cy.toNumber(), r.toNumber(),
                        Graphics.ARC_CLOCKWISE, a.toNumber(), end.toNumber());
                }
                a -= 8.0;
            }
        }
        var p = polar(cx, cy, r, theta);
        drawSunMoon(dc, s, p[0], p[1], isDay, mauve, bg, true);
    }

    // True when a dot of radius dr at (x, y) comes closer than minGap to any box
    private function nearBox(x as Float, y as Float, dr as Float, boxes as Array,
            minGap as Float) as Boolean {
        for (var i = 0; i < boxes.size(); i++) {
            var b = boxes[i] as Array;
            var ex = 0.0;
            if (x < (b[0] as Float)) { ex = (b[0] as Float) - x; }
            else if (x > (b[2] as Float)) { ex = x - (b[2] as Float); }
            var ey = 0.0;
            if (y < (b[1] as Float)) { ey = (b[1] as Float) - y; }
            else if (y > (b[3] as Float)) { ey = y - (b[3] as Float); }
            if (Math.sqrt(ex * ex + ey * ey) - dr < minGap) { return true; }
        }
        return false;
    }

    // Sun: mauve disc r9 + halo ring r14. Moon: crescent (disc minus offset bg disc).
    private function drawSunMoon(dc as Graphics.Dc, s as Float, x as Float, y as Float,
            isDay as Boolean, mauve as Number, bg as Number, halo as Boolean) as Void {
        dc.setColor(mauve, Graphics.COLOR_TRANSPARENT);
        if (isDay) {
            if (halo) {
                dc.setPenWidth(2); // spec 1.5, pen width is integer
                dc.drawCircle(x.toNumber(), y.toNumber(), (14 * s).toNumber());
            }
            dc.fillCircle(x.toNumber(), y.toNumber(), (9 * s).toNumber());
        } else {
            dc.fillCircle(x.toNumber(), y.toNumber(), (10 * s).toNumber());
            dc.setColor(bg, Graphics.COLOR_TRANSPARENT);
            dc.fillCircle((x + 5 * s).toNumber(), (y - 3 * s).toNumber(), (8 * s).toNumber());
        }
    }

    // --- Recovery icons: monochrome Subtext0, 16px box, pen 2, center y=300 ---
    private function iconHeart(dc as Graphics.Dc, s as Float, x as Float, y as Float, col as Number) as Void {
        dc.setColor(col, Graphics.COLOR_TRANSPARENT);
        dc.fillCircle((x - 4*s).toNumber(), (y - 2*s).toNumber(), (4*s).toNumber());
        dc.fillCircle((x + 4*s).toNumber(), (y - 2*s).toNumber(), (4*s).toNumber());
        dc.fillPolygon([[(x - 8*s).toNumber(), (y - 1*s).toNumber()],
            [(x + 8*s).toNumber(), (y - 1*s).toNumber()],
            [x.toNumber(), (y + 7*s).toNumber()]]);
    }
    private function iconBody(dc as Graphics.Dc, s as Float, x as Float, y as Float,
            col as Number, level as Float) as Void {
        dc.setColor(col, Graphics.COLOR_TRANSPARENT);
        dc.setPenWidth(2);
        dc.drawRoundedRectangle((x - 9*s).toNumber(), (y - 5*s).toNumber(),
            (16*s).toNumber(), (10*s).toNumber(), (2*s).toNumber());
        dc.fillRectangle((x + 7*s).toNumber(), (y - 2*s).toNumber(), (2*s).toNumber(), (4*s).toNumber());
        if (level >= 0.0) {
            var fw = (12.0 * level + 0.5).toNumber();
            if (fw > 0) { dc.fillRectangle((x - 7*s).toNumber(), (y - 3*s).toNumber(), (fw*s).toNumber(), (6*s).toNumber()); }
        }
    }
    private function iconRecovery(dc as Graphics.Dc, s as Float, x as Float, y as Float, col as Number) as Void {
        dc.setColor(col, Graphics.COLOR_TRANSPARENT);
        dc.setPenWidth(2);
        dc.drawArc(x.toNumber(), y.toNumber(), (7*s).toNumber(),
            Graphics.ARC_COUNTER_CLOCKWISE, 120, 60);
        var tip = polar(x, y, 7.0*s, 60.0);
        dc.fillPolygon([[tip[0].toNumber(), (tip[1] - 4*s).toNumber()],
            [(tip[0] - 4*s).toNumber(), (tip[1] + 2*s).toNumber()],
            [(tip[0] + 3*s).toNumber(), (tip[1] + 3*s).toNumber()]]);
    }
    private function iconSleep(dc as Graphics.Dc, s as Float, x as Float, y as Float,
            col as Number, bg as Number) as Void {
        dc.setColor(col, Graphics.COLOR_TRANSPARENT);
        dc.fillCircle(x.toNumber(), y.toNumber(), (7*s).toNumber());
        dc.setColor(bg, Graphics.COLOR_TRANSPARENT);
        dc.fillCircle((x + 4*s).toNumber(), (y - 3*s).toNumber(), (6*s).toNumber());
    }

    private function drawLetterspaced(dc as Graphics.Dc, s as Float, str as String,
            bat as Float, color as Number, mauve as Number) as Void {
        var font = vfont((20*s).toNumber(), Graphics.FONT_XTINY);
        var extra = 2.0 * s;
        var suffix = (bat < 20) ? " · " + bat.format("%d") + "%" : "";
        var total = dc.getTextWidthInPixels(str, font) + extra * (str.length() - 1);
        if (suffix.length() > 0) { total += dc.getTextWidthInPixels(suffix, font); }
        var x = 227.0 * s - total / 2.0;
        var y = (50 * s).toNumber();
        dc.setColor(color, Graphics.COLOR_TRANSPARENT);
        for (var i = 0; i < str.length(); i++) {
            var ch = str.substring(i, i + 1);
            dc.drawText(x.toNumber(), y, font, ch,
                Graphics.TEXT_JUSTIFY_LEFT | Graphics.TEXT_JUSTIFY_VCENTER);
            x += dc.getTextWidthInPixels(ch, font) + extra;
        }
        if (suffix.length() > 0) {
            dc.setColor(mauve, Graphics.COLOR_TRANSPARENT);
            dc.drawText((x - extra).toNumber(), y, font, suffix,
                Graphics.TEXT_JUSTIFY_LEFT | Graphics.TEXT_JUSTIFY_VCENTER);
        }
    }

    private function drawBottom(dc as Graphics.Dc, s as Float, isDay as Boolean,
            text as Number, sub0 as Number, sub1 as Number, mauve as Number,
            ground as Number,
            shortInfo as Gregorian.Info, hourNow as Number, minNow as Number) as Void {
        // Data + raw logs
        var hr = null;
        var ai = Activity.getActivityInfo();
        if (ai != null && ai.currentHeartRate != null) { hr = ai.currentHeartRate; }
        if (hr == null) {
            try {
                var hist = ActivityMonitor.getHeartRateHistory(1, true);
                var sample = (hist == null) ? null : hist.next();
                if (sample != null && sample.heartRate != null
                        && sample.heartRate != ActivityMonitor.INVALID_HR_SAMPLE) { hr = sample.heartRate; }
            } catch (e) { hr = null; }
        }
        var body = compVal(_types[0]);
        if (body == null) {
            try {
                var bh = SensorHistory.getBodyBatteryHistory(
                    {:period => 20, :order => SensorHistory.ORDER_NEWEST_FIRST});
                var bs = (bh == null) ? null : bh.next();
                while (bs != null && body == null) {
                    if (bs.data != null) { body = bs.data; }
                    else { bs = bh.next(); }
                }
            } catch (e) {}
        }
        if (_ovHr != null) { hr = ((_ovHr as Lang.Number) < 0) ? null : _ovHr; }
        if (_ovBody != null) { body = _ovBody; }
        var rec = compVal(_types[1]);
        var slp = compVal(_types[2]);
        var wkRaw = compVal(_types[3]);
        var wkUnit = null;
        try { var c = Complications.getComplication(new Complications.Id(_types[3])); if (c != null) { wkUnit = c.unit; } } catch (e) {}
        if (DEBUG_CASE >= 0) {
            System.println("RAW hr=" + hr + " body=" + body + " rec=" + rec + " slp=" + slp + " week=" + wkRaw + " unit=" + wkUnit);
        }
        var recStr = "--";
        if (rec != null && isNum(rec)) { var mins=(rec as Lang.Numeric).toNumber(); recStr=(mins/60).toString()+"h"+(mins%60).format("%02d"); }
        var values=[fmtInt(hr), fmtInt(body), recStr, fmtInt(slp)];
        // Weekly plan: "0,10,8,10,0,8,12" from firstDayOfWeek; goal = sum.
        // Empty/parse error -> weeklyGoalKm/7 each day.
        var goalProp=48.0; var gp=Application.Properties.getValue("WeeklyGoalKm");
        if (gp!=null) { goalProp=(gp as Lang.Numeric).toFloat(); }
        var planDays=[] as Array; var planValid=false;
        var pp=Application.Properties.getValue("weeklyPlanKm");
        if (pp!=null && pp instanceof Lang.String && (pp as Lang.String).length()>0) {
            var str=pp as Lang.String; var vals=[]; var cur=""; var ok=true;
            for (var i=0;i<=str.length();i++) {
                var ch=(i<str.length())?str.substring(i,i+1):",";
                if (ch.equals(",")) {
                    if (cur.length()==0) { ok=false; break; }
                    var v=cur.toFloat();
                    if (v==null || v<0.0) { ok=false; break; }
                    vals.add(v); cur="";
                } else if (!ch.equals(" ")) { cur+=ch; }
            }
            if (ok && vals.size()==7) { planDays=vals; planValid=true; }
        }
        var goal=0.0;
        if (planValid) { for (var i=0;i<7;i++) { goal+=(planDays[i] as Lang.Float); } }
        if (!planValid || goal<=0.0) {
            planDays=[]; for (var i=0;i<7;i++) { planDays.add(goalProp/7.0); }
            goal=goalProp;
        }
        var firstDay=System.getDeviceSettings().firstDayOfWeek;
        var dow=(shortInfo.day_of_week as Lang.Number).toNumber();
        var todayIdx=(dow-firstDay+7)%7;
        var planKm=0.0;
        for (var i=0;i<todayIdx;i++) { planKm+=(planDays[i] as Lang.Float); }
        planKm+=(planDays[todayIdx] as Lang.Float)*(hourNow*60.0+minNow)/1440.0;
        var wk=null;
        if (wkRaw!=null && isNum(wkRaw)) { wk=(wkRaw as Lang.Numeric).toFloat()/1000.0; } // SDK: meters
        if (_ovWeekKm>=0.0) { wk=_ovWeekKm; }
        var wkStr=(wk==null)?"--":wk.format("%.1f");
        var goalStr=(goal==goal.toNumber().toFloat())?goal.toNumber().toString():goal.format("%.1f");
        var suffix="/"+goalStr+" km";
        var valueFont=vfont((36*s).toNumber(), Graphics.FONT_TINY);
        var weekFont=vfont((52*s).toNumber(), Graphics.FONT_NUMBER_MILD);
        var smallFont=vfont((20*s).toNumber(), Graphics.FONT_XTINY);
        var cols=[82,182,277,372];
        var C=Graphics.TEXT_JUSTIFY_CENTER|Graphics.TEXT_JUSTIFY_VCENTER;
        var bodyLevel=-1.0;
        if (body!=null && isNum(body)) { bodyLevel=(body as Lang.Numeric).toFloat()/100.0; if(bodyLevel>1.0){bodyLevel=1.0;} }
        for (var i=0;i<4;i++) {
            var x=(cols[i]*s).toNumber();
            var iy=300.0*s;
            if (i==0) { iconHeart(dc,s,x.toFloat(),iy,sub0); }
            else if (i==1) { iconBody(dc,s,x.toFloat(),iy,sub0,bodyLevel); }
            else if (i==2) { iconRecovery(dc,s,x.toFloat(),iy,sub0); }
            else { iconSleep(dc,s,x.toFloat(),iy,sub0,ground); }
            dc.setColor(sub1,Graphics.COLOR_TRANSPARENT);
            dc.drawText(x,(329*s).toNumber(),valueFont,values[i],C);
        }
        // V6.8 week row: "17.8 /48 km" centered on x=227, shared baseline y=398.
        // The plan delta moves to its own line below ("PLAN −3.4") so it no
        // longer reads like an exponent.
        var L=Graphics.TEXT_JUSTIFY_LEFT|Graphics.TEXT_JUSTIFY_VCENTER;
        var weekY=398.0*s-(fHeight(weekFont)/2.0-Graphics.getFontDescent(weekFont));
        var goalY=398.0*s-(fHeight(smallFont)/2.0-Graphics.getFontDescent(smallFont));
        var wW=dc.getTextWidthInPixels(wkStr,weekFont);
        var gap=6.0*s;
        var gW=dc.getTextWidthInPixels(suffix,smallFont);
        var x0=227.0*s-(wW+gap+gW)/2.0;
        dc.setColor(text,Graphics.COLOR_TRANSPARENT);
        dc.drawText(x0.toNumber(),weekY.toNumber(),weekFont,wkStr,L);
        dc.setColor(sub0,Graphics.COLOR_TRANSPARENT);
        dc.drawText((x0+wW+gap).toNumber(),goalY.toNumber(),smallFont,suffix,L);
        // Week arc + plan tick LAST
        var track=isDay?0xACB0BE:0x51576D;
        var cx=(227*s).toNumber(); var cy=(227*s).toNumber();
        dc.setPenWidth((10*s).toNumber());
        dc.setColor(track,Graphics.COLOR_TRANSPARENT);
        dc.drawArc(cx,cy,(212*s).toNumber(),Graphics.ARC_COUNTER_CLOCKWISE,220,320);
        if (wk!=null && goal>0.0) {
            var p=wk/goal; if(p>1.0){p=1.0;}
            if (p>=0.005) { dc.setColor(mauve,Graphics.COLOR_TRANSPARENT); dc.drawArc(cx,cy,(212*s).toNumber(),Graphics.ARC_COUNTER_CLOCKWISE,220,220+(100.0*p).toNumber()); }
        }
        // Plan tick drawn LAST: short notch sitting on the track (r 205..219, pen 3)
        var kp=(goal>0.0)?planKm/goal:0.0; if(kp>1.0){kp=1.0;} if(kp<0.0){kp=0.0;}
        var ang=220.0+100.0*kp;
        var p1=polar(227.0*s,227.0*s,205.0*s,ang);
        var p2=polar(227.0*s,227.0*s,219.0*s,ang);
        dc.setPenWidth(3); dc.setColor(text,Graphics.COLOR_TRANSPARENT);
        dc.drawLine(p1[0].toNumber(),p1[1].toNumber(),p2[0].toNumber(),p2[1].toNumber());
        // Plan delta line, centered at x=227, y=416, size 20: "PLAN" Subtext0 + signed km Text
        if (wk!=null) {
            var delta=wk-planKm;
            var mag=(delta<0.0)?-delta:delta;
            var dNum=((delta<-0.05)?"−":"+")+mag.format("%.1f");
            var dLbl="PLAN ";
            var lW=dc.getTextWidthInPixels(dLbl,smallFont);
            var nW=dc.getTextWidthInPixels(dNum,smallFont);
            var dx0=227.0*s-(lW+nW)/2.0;
            var dy=(416*s).toNumber();
            dc.setColor(sub0,Graphics.COLOR_TRANSPARENT);
            dc.drawText(dx0.toNumber(),dy,smallFont,dLbl,L);
            dc.setColor(text,Graphics.COLOR_TRANSPARENT);
            dc.drawText((dx0+lW).toNumber(),dy,smallFont,dNum,L);
        }
    }

    private function drawAod(dc as Graphics.Dc, s as Float, timeStr as String,
            theta as Float, isDay as Boolean, minute as Number) as Void {
        dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_BLACK); dc.clear();
        var offsets = [[0,0],[4,0],[0,4],[-4,0],[0,-4]];
        var o = offsets[minute % 5];
        var dx = o[0]; var dy = o[1];
        dc.setPenWidth(1);
        dc.setColor(0x51576D, Graphics.COLOR_TRANSPARENT);
        dc.drawLine((91 * s).toNumber() + dx, (280 * s).toNumber() + dy,
            (363 * s).toNumber() + dx, (280 * s).toNumber() + dy);
        dc.setColor(0x737994, Graphics.COLOR_TRANSPARENT);
        // V6.8: same Roboto Condensed vector face as the awake time, so the
        // digits don't change typeface on wake; system font only as fallback
        var aodPx = (100 * s).toNumber();
        var aodFont = (_fonts[aodPx] != null)
            ? vfont(aodPx, Graphics.FONT_NUMBER_HOT)
            : pickFont(dc,
                [Graphics.FONT_NUMBER_HOT, Graphics.FONT_NUMBER_MEDIUM,
                 Graphics.FONT_NUMBER_MILD],
                timeStr, 110.0, 110.0, 300.0, s);
        dc.drawText((227 * s).toNumber() + dx, (190 * s).toNumber() + dy,
            aodFont, timeStr,
            Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
        // Sun/moon dot only (no path in AOD)
        var p = polar(227.0 * s + dx, 280.0 * s + dy, 190.0 * s, theta);
        drawSunMoon(dc, s, p[0], p[1], isDay,
            isDay ? 0x8839EF : 0xCA9EE6, Graphics.COLOR_BLACK, false);
    }
}
