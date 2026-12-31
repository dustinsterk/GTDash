/*****************************************************************************
**  GTDash.qml  —  modern blue-sweep tachometer cluster (SINGLE-FILE build)
**
**  Gauge + settings menu in one component (dash.json points here). Pure
**  QtQuick 2 core (no QtGraphicalEffects / Controls) so it stays portable to
**  the IC7's Qt 5.12. Telltale icons are PNGs in assets/.
**
**  The settings screen is a full menu: an RGB colour scheme, shift /
**  rpm-limit / rpm-damping, speed + distance units, and the Coolant / Fuel /
**  Oil-temp / Oil-pressure / Battery / AFR high-low-unit ranges, plus a
**  nightlight dimmer. The list scrolls when it overflows.
**
**     Up                  open the settings menu
**     Left / Right        move between settings
**     Up / Down           change the selected value (hold to ramp)
**     EXIT row + Up       save to the resolved config path (see cfgCandidates) & close
**
**  D-pad read from rpmtest.inputsdata (udp_packetdata fallback):
**     up 0x20  down 0x2000  left 0x20000000  right 0x40000000
**  While the menu is open, rpmtest.settings_on_offdata is set to 1.
**
**  Which settings drive this dash's visuals vs. are stored only:
**    drive visuals : RED/GREEN/BLUE (accent), SHIFT RPM, RPM LIMIT,
**                    RPM DAMPING, SPEED/DIST/COOLANT units, COOLANT HIGH
**                    (temp warn), FUEL LOW (low-fuel warn), NIGHTLIGHT, the
**                    OIL TEMP / OIL PRESS / AFR high-low-unit triplets (each
**                    drives a side bar-gauge), and BATTERY HIGH/LOW (drive
**                    the battery-voltage readout's level + warning), COOLANT LOW
**                    (bottom of the coolant bar), FUEL HIGH (sender reading
**                    shown as 100%), FUEL DAMP (fuel filter), and the TIRES
**                    card settings (TPMS, IC7 firmware 6.03+).
**
**  Bottom row also has a RACE button (inputsdata 0x800000), a SPORT button
**  (0x1000000), and a battery-voltage readout (batteryvoltagedata).
**
** ===========================================================================
**  IC7 HARDWARE NOTES  (lessons that differ from the desktop simulator — read
**  these before shipping any new dash; the sim hides all of them)
** ===========================================================================
**  1. FONTS — the IC7's Qt does NOT alias the generic "sans-serif" to a sans
**     font; it falls back to a SERIF and everything looks wrong. Bundle a TTF
**     and load it with FontLoader (see uiFontR/uiFontB + the `ff` property),
**     then use that family in every ctx.font. Repaint when the font loads.
**     The bundled font must also contain any glyphs you draw (e.g. the degree
**     sign \u00B0).
**
**  2. INPUT — some IC7 backends update rpmtest.inputsdata WITHOUT emitting a
**     property-change signal, so `Connections { onInputsdataChanged }` may
**     never fire (the menu never opens). POLL evalEdges() on a ~50 ms Timer as
**     well. evalEdges() is edge-triggered (pUp/pDown/...), so polling and the
**     signal together never double-act. Confirm the D-pad bit too (up 0x20).
**
**  3. CANVAS arcTo IS UNRELIABLE on the IC7's Qt 5.12 paint engine. It draws
**     diagonal/triangular corners and collapses short rounded rects to nothing
**     (a radius-4 corner on an 8 px-tall bar disappeared entirely). Build
**     rounded rectangles with quadraticCurveTo and CLAMP the radius to half the
**     smaller side (see rr()); draw tiny bars as plain fillRect.
**
**  4. PERFORMANCE — Canvas is CPU-rasterised then uploaded each frame, which is
**     the expensive path on the IC7. This dash uses just ONE canvas, and it
**     never moves:
**       * `bg`    — static chrome (bezel, baseline ticks, labels, centre disc/
**                   pill, panel boxes), full-screen but painted ONCE. It repaints
**                   only when a setting that changes the chrome does (rpm scale,
**                   side-gauge units).
**     EVERYTHING that moves is declarative scene-graph geometry, composited on
**     the GPU with no rasterisation:
**       * tach    — a Repeater of Rectangle spokes (one per 100 rpm), each
**                   rotated to its angle, lit/unlit by an opacity binding on
**                   rpmDisplay; a wider low-opacity sibling per spoke is the glow.
**                   As the needle moves, only the few spokes it crosses flip — the
**                   scene graph re-uploads just those nodes.
**       * readouts— centre gear/rpm/speed, the four side gauges, battery, fuel,
**                   odo/trip: Text/Rectangle nodes bound to their values.
**     There is no repaint timer and no per-frame canvas anywhere, so a
**     parked or steady-cruising dash does ~zero paint work and even a hard rev is
**     just opacity/rotation changes on existing nodes. The tach + readouts hide
**     for free while the menu is open (visible: !menuOpen / the overlay covers
**     them). The settings menu is an item-based ListView (not a Canvas), so only
**     changed rows repaint and off-screen rows recycle.
**
**  5. CONFIG FILE — two IC7 FileIO quirks, both handled in loadConfig/saveConfig:
**     (a) READ is one-line-per-open: openforreading() then the FIRST
**         readopenfile(i) returns line i; any further read in the same open
**         returns empty. So re-open before EVERY line: open/read(i)/close, per
**         line (see rline()). Reading all lines in one open returns only line 0.
**     (b) FileIO does NOT create the file on a read. SEED on first run: if
**         loadConfig() finds nothing, saveConfig() writes defaults. Write the
**         whole file in a SINGLE writetoopenfile() call.
**     Also wrap settings_on_offdata writes in try/catch — if a backend exposes
**     it read-only, the throw must not break the input bookkeeping.
**
**  6. RESOLUTION — the layout is a fixed 800x480; an anchored fill stretches if
**     the panel differs. Confirm the real panel size before trusting spacing.
** ===========================================================================
*****************************************************************************/
import QtQuick 2.7
import FileIO 1.0

Item {
    id: root
    width: 800; height: 480

    // ---- data interface (real rpmtest field names, dot-notation) ----------
    property var d: (typeof rpmtest !== 'undefined') ? rpmtest : null
    property real rpm:       d ? d.rpmdata          : 0
    property real speed:     d ? d.speeddata        : 0      // km/h
    property real peakRpm:   0      // session high-water marks (PEAK card); in-memory,
    property real peakSpeed: 0      // km/h canonical -> reset on power cycle
    property real peakOilTemp:     -1e9   // session max, C canonical
    property real peakCoolant:     -1e9   // session max, C canonical
    property real peakOilPressMax: -1e9   // session max, PSI canonical
    property real peakOilPressMin:  1e9   // session min, PSI canonical (low oil press = danger)
    property real peakAfrMax:      -1e9   // session max, AFR canonical (leanest)
    property real peakAfrMin:       1e9   // session min, AFR canonical (richest)
    onSpeedChanged:     if (speed     > peakSpeed)   peakSpeed   = speed
    onOiltempChanged:   if (oiltemp   > peakOilTemp) peakOilTemp = oiltemp
    onWatertempChanged: if (watertemp > peakCoolant) peakCoolant = watertemp
    // AFR / oil-pressure peaks only count with the engine running: a stopped engine
    // reports 0 from both sensors, which would pin the session lows at 0
    onAfrChanged:       { if (rpm <= 500 || afr <= 0) return;
                          if (afr > peakAfrMax) peakAfrMax = afr;
                          if (afr < peakAfrMin) peakAfrMin = afr; }
    function resetPeaks() {
        peakRpm = 0; peakSpeed = 0;
        peakOilTemp = -1e9; peakCoolant = -1e9;
        peakOilPressMax = -1e9; peakOilPressMin = 1e9;
        peakAfrMax = -1e9; peakAfrMin = 1e9;
        settingsRev += 1;
    }
    property int  gearpos:   d ? d.geardata         : 0
    property real watertemp: d ? d.watertempdata    : 0      // °C
    property real fuelRaw:   d ? d.fueldata         : 0      // sender 0..100 %
    // FUEL HIGH = the sender reading for a full tank, so that reading shows 100%
    property real fuel:      Math.max(0, Math.min(100, fuelRaw * 100 / Math.max(1, fuelHigh)))
    property real odometer:  d ? (d.odometer0data    / 10) : 0   // km
    property real tripmeter: d ? (d.tripmileage0data / 10) : 0   // km (real so TRIP shows a decimal)
    property int  inputs:    d ? d.inputsdata       : 0
    // ECU ASCII status text over CAN (e.g. "TPMS Fault", "Slip %"). Host may send
    // it as a string or a NUL-terminated byte array; decode both. The raw read is
    // a binding so it stays reactive; absent in the sim -> "" (line stays hidden).
    // Read as a QML string so the host QByteArray/QString is coerced cleanly (the
    // reference dash does the same). Then sanitise: keep printable ASCII up to the
    // first NUL and trim. This drops the stray control/padding bytes that render as
    // boxes ("[]") while a multi-frame ECU message is still streaming in.
    // ECU ASCII status text (CAN canasciidata), shown raw. Read as a QML string
    // so the host value is coerced cleanly, then drop control / non-printable
    // bytes (which would render as boxes) and trim the ends — without truncating
    // at NULs. No buffering, assembly or rate-limiting: the line always reflects
    // exactly the current value the ECU is sending, and clears when it clears.
    property string canAsciiRaw: d ? d.canasciidata : ""
    readonly property string canAsciiStr: {
        var src = root.canAsciiRaw;
        if (!src) return "";
        var out = "";
        for (var i = 0; i < src.length; i++) {
            var c = src.charCodeAt(i);
            if (c >= 32 && c < 127) out += src.charAt(i);   // keep printable ASCII; drop NUL/control/high bytes
        }
        return root.canAsciiCollapse(out.trim());
    }
    // True if b is the same characters as a in a rotated order once spaces are
    // removed (b is a rotation of a). Recognises a no-separator repeat that the
    // collapse reordered ("7% Slip" vs "Slip7%", "LTC Off" vs "OffLTC") so the
    // display can hold the version already shown instead of flipping to the garble.
    function canAsciiSameRotation(a, b) {
        // a = fresh candidate, b = the text already on screen. Only treat a as
        // a garbled rotation of b when a has NO separator but b DOES -- i.e. a
        // is the space-stripped, reordered repeat ("Slip7%" of "7% Slip"). Two
        // distinct single words that happen to be rotations (STOP/POST) both
        // lack spaces and so are left alone (hardened residual-risk guard).
        if (a.indexOf(" ") >= 0 || b.indexOf(" ") < 0) return false;
        var x = a.split(" ").join(""), y = b.split(" ").join("");
        if (!x.length || x.length !== y.length || x === y) return false;
        return (x + x).indexOf(y) >= 0;
    }
    // Message severity: faults outrank info. Drives BOTH the min-dwell and the
    // severity-hold gate in canAsciiSettle (one notion, no separate priority).
    function canAsciiSeverity(s) {
        if (!s) return 0;                                   // blank
        return (s.indexOf("FAULT") >= 0 || s === "TPMS") ? 2 : 1;   // 2 = fault-class, 1 = info
    }
    // Collapse a host buffer that does not self-clear and piles a message up.
    // Word-level only: drop word-fragments left by a window that opened or closed
    // mid-word, drop consecutive duplicate words, then collapse an exact repeated
    // phrase to one copy. Distinct messages ("TPMS FAULT", "Boost Control Fault
    // Detected") have no such repeat and pass through untouched.
    // NOTE: a char-level "smallest period" collapse was tried and removed -- it
    // mangled FAULT. Do NOT reintroduce it.
    function canAsciiCollapse(out) {
        if (!out.length) return "";
        var w = out.split(/\s+/);
        // The host window can open or close mid-word, so the first token may be a
        // SUFFIX of the real word ("AULT FAULT", "T FAULT", "ULT FAULT") and the
        // last token a PREFIX of it ("FAULT FAU", "LT FAULT FAU"). Drop those
        // partials. (substring, not endsWith/startsWith, for Qt 5.12.8 V4 safety.)
        if (w.length >= 2) {
            var f = w[0], s = w[1];
            if (f.length < s.length && s.substring(s.length - f.length) === f) w.shift();
        }
        if (w.length >= 2) {
            var e = w[w.length - 1], q = w[w.length - 2];
            if (e.length < q.length && q.substring(0, e.length) === e) w.pop();
        }
        var c = [];                                                // collapse consecutive duplicate words
        for (var a = 0; a < w.length; a++)
            if (a === 0 || w[a] !== w[a - 1]) c.push(w[a]);
        var n = c.length;                                          // collapse an exact repeated phrase
        for (var pp = 1; pp <= (n >> 1); pp++) {
            if (n % pp !== 0) continue;
            var rep = true;
            for (var j = pp; j < n; j++) { if (c[j] !== c[j - pp]) { rep = false; break; } }
            if (rep) return c.slice(0, pp).join(" ");
        }
        return c.join(" ");
    }
    property real oiltemp:   d ? d.oiltempdata      : 0      // °C (native)
    property real oilpress:  d ? (d.oilpressuredata * 14.5038) : 0  // native BAR -> PSI (canonical)
    // Smoothed oil-pressure display: sweeps up from 0 as the engine builds
    // pressure on start (and eases down on shut-off) instead of snapping.
    property real oilPressShown: 0
    Behavior on oilPressShown { SmoothedAnimation { velocity: 60 } }   // ~PSI/sec
    onOilpressChanged: { oilPressShown = oilpress;
                         if (oilpress > peakOilPressMax) peakOilPressMax = oilpress;
                         if (rpm > 500 && oilpress < peakOilPressMin) peakOilPressMin = oilpress; }   // engine running only
    property real afr:       d ? (d.o2data * 14.7)  : 0      // native lambda -> AFR (canonical, x14.7)
    // BATTERY OFFSET corrects the IC7's voltage reading to match a meter at the battery;
    // it is applied here, so the readout, level, warnings and HIGH/LOW all use it
    property real batteryRaw: d ? d.batteryvoltagedata : 0    // volts, as reported
    property real battery:   batteryRaw > 0 ? batteryRaw + batteryOffset : 0
    property real batteryShown: 0   // debounced volts actually shown (see battery throttle timer)

    // =======================================================================
    //  SETTABLE CONFIG  (the menu writes these directly; persisted to disk)
    // =======================================================================
    // --- engine / tach ---
    property int  rpmredline: 7000     // SHIFT RPM  (tach turns red above this)
    property int  rpmmax:     9000     // RPM LIMIT  (full-scale rpm)
    property int  rpmDamp:    3        // RPM DAMPING (1 = snappy ... 10 = smooth)

    // --- colour scheme: the accent is built from RGB ---
    property int  red:   47            // default 47/134/255 == GT blue #2f86ff
    property int  green: 134
    property int  blue:  255

    // --- units ---
    property int  speedunits: 0        // 0 = km/h, 1 = mph
    property int  distunits:  2        // 0 = km, 1 = miles, 2 = AUTO (follow speed) — ODO + trip
    property int  tempunits:  0        // coolant 0 = °C, 1 = °F

    // --- bar-gauge ranges ---
    property real coolantHigh:   110   // °C (canonical) — coolant turns red at/above
    property real coolantLow:    60    // °C (canonical)
    property int  fuelHigh:      100   // sender % that reads as a full tank (100 = no scaling)
    property int  fuelLow:       15    // % — fuel bar turns red below this
    property int  fuelDamp:      3
    // TEMP INPUT: what is wired to the IC7 oil-temp channel. Each choice keeps its
    // own limits: oilTempHigh/Low are the live pair, altTempHigh/Low the other one's.
    property int  tempInput:     1     // 0 = IAT, 1 = OIL TEMP
    property real oilTempHigh:   130   // °C (canonical)
    property real oilTempLow:    80    // °C (canonical)
    property real altTempHigh:   75    // °C (canonical)
    property real altTempLow:    10    // °C (canonical)
    readonly property bool   isOil:    tempInput === 1
    readonly property string tempName: isOil ? "OIL TEMP" : "IAT"
    function toggleTempInput() {
        var h = oilTempHigh, l = oilTempLow;
        oilTempHigh = altTempHigh; oilTempLow = altTempLow;
        altTempHigh = h; altTempLow = l;
        tempInput = isOil ? 0 : 1;
    }
    property int  oilTempUnits:  0     // 0 = °C, 1 = °F, 2 = OFF (blank)
    property real oilPressHigh:  90    // PSI (canonical)
    property real oilPressLow:   15    // PSI (canonical)
    property int  oilPressUnits: 1     // 0 = PSI, 1 = BAR, 2 = OFF  (sensor native BAR)
    property real batteryHigh:   14.8
    property real batteryLow:    11.8
    property real batteryOffset: 0.0     // volts added to the reading (-2.0 .. +2.0)
    property real afrHigh:       1.02   // O2 limits stored in LAMBDA (1.02 = 15.0 AFR)
    property real afrLow:        0.82   //                            (0.82 = 12.0 AFR)
    property int  afrSource:     1     // O2 DISPLAY: 0 = AFR, 1 = LAMBDA, 2 = OFF
                                       // (o2data is native lambda -> afr is canonical AFR)
    // afr is canonical AFR; afrShown converts it to the selected display unit
    readonly property real afrShown: afrSource === 1 ? afr / 14.7   // LAMBDA
                                   : afr                            // AFR  (OFF hides the gauge)

    // Each unit/source setting has an OFF state (the highest value) that hides
    // that side gauge entirely — both its panel box (static layer) and its live
    // content (dynamic layer): oil-temp/oil-press/coolant OFF=2, AFR OFF=3.
    readonly property bool showOilTemp:  oilTempUnits  <= 1                 // °C/°F only; OFF(2) blank
    readonly property bool showOilPress: oilPressUnits !== 2
    readonly property bool showCoolant:  tempunits     !== 2
    readonly property bool showAfr:      afrSource     !== 2
    readonly property bool showPeak:     showPeakGauge                       // PEAK card occupies a chosen corner slot
    property bool showPeakGauge:     false  // SHOW PEAK GAUGE menu toggle (default off)
    property int  peakGaugePosition: 1      // PEAK POSITION: 1=top-left 2=top-right 3=bottom-left 4=bottom-right
    // which metrics the PEAK card lists (default RPM+SPEED = original behaviour)
    property bool peakShowRpm:      true
    property bool peakShowSpeed:    true
    property bool peakShowAfr:      false
    property bool peakShowOilTemp:  false
    property bool peakShowOilPress: false
    property bool peakShowCoolant:  false
    // {label,text} per enabled metric, converted to the user's units at read time
    readonly property var peakRows: {
        var a = [];
        var rpmRow = { label: "RPM", text: String(Math.round(peakRpm)) };
        var spdRow = { label: (speedunits === 0 ? "KM/H" : "MPH"),
                       text: String(Math.round(speedunits === 0 ? peakSpeed : peakSpeed * 0.621371)) };
        if (placementSwap) { if (peakShowSpeed) a.push(spdRow); if (peakShowRpm) a.push(rpmRow); }
        else               { if (peakShowRpm) a.push(rpmRow); if (peakShowSpeed) a.push(spdRow); }
        if (peakShowAfr)      a.push({ label: (afrSource === 1 ? "\u03BB" : "AFR"),
                                       text: peakFmtAfr(peakAfrMin) + "\u2013" + peakFmtAfr(peakAfrMax) });
        if (peakShowOilTemp)  a.push({ label: (isOil ? "OIL T" : "IAT"), text: peakFmtTemp(peakOilTemp, oilTempUnits) });
        if (peakShowOilPress) a.push({ label: "OIL P", text: peakFmtPressRange(peakOilPressMin, peakOilPressMax) });
        if (peakShowCoolant)  a.push({ label: "COOL",  text: peakFmtTemp(peakCoolant, tempunits) });
        return a;
    }
    readonly property int peakRowH: Math.max(9, Math.min(24, Math.floor((74 - (Math.max(1, peakRows.length) - 1)) / Math.max(1, peakRows.length))))
    readonly property int peakMaxVal: { var m = 1; for (var i = 0; i < peakRows.length; i++) m = Math.max(m, peakRows[i].text.length);  return m; }
    readonly property int peakMaxLab: { var m = 1; for (var j = 0; j < peakRows.length; j++) m = Math.max(m, peakRows[j].label.length); return m; }
    // ONE uniform font for the whole card: the largest that fits the row height
    // and the longest label/value, so every row matches (no per-cell shrink)
    readonly property int peakFont: Math.max(9, Math.min(20, peakRowH - 2,
                                     Math.floor(84 / (peakMaxVal * 0.60)),
                                     Math.floor(58 / (peakMaxLab * 0.60))))
    // vertically centre the list in the space under the PEAK header
    readonly property int peakColY: Math.round(28 + Math.max(0,
                                     (74 - (peakRows.length * peakRowH + Math.max(0, peakRows.length - 1))) / 2))
    function peakFmtTemp(c, units) {
        if (c <= -1e8) return "--";
        return String(Math.round(units === 1 ? c * 9/5 + 32 : c)) + (units === 1 ? "\u00B0F" : "\u00B0C");
    }
    function peakFmtPressRange(lo, hi) {
        if (hi <= -1e8) return "--";
        if (lo >= 1e8) return (oilPressUnits === 0 ? String(Math.round(hi)) + " PSI" : (hi / 14.5038).toFixed(1) + " BAR");
        if (oilPressUnits === 0) return String(Math.round(lo)) + "\u2013" + String(Math.round(hi)) + " PSI";
        return (lo / 14.5038).toFixed(1) + "\u2013" + (hi / 14.5038).toFixed(1) + " BAR";
    }
    function peakFmtAfr(a) {
        if (a <= -1e8 || a >= 1e8) return "--";
        return afrSource === 1 ? (a / 14.7).toFixed(2) : a.toFixed(1);
    }
    // peak-card corner coordinates + which corner gauge the card displaces
    readonly property real peakX: (peakGaugePosition === 2 || peakGaugePosition === 4) ? 612 : 12
    readonly property real peakY: (peakGaugePosition === 1 || peakGaugePosition === 2) ? 96  : 214
    readonly property bool peakAtOilPress: showPeak && peakGaugePosition === 1
    readonly property bool peakAtAfr:      showPeak && peakGaugePosition === 2
    readonly property bool peakAtOilTemp:  showPeak && peakGaugePosition === 3
    readonly property bool peakAtCoolant:  showPeak && peakGaugePosition === 4
    function peakOccupies(k) {
        return (k === "oilpress" && peakAtOilPress) || (k === "afr"     && peakAtAfr)
            || (k === "oiltemp"  && peakAtOilTemp)  || (k === "coolant" && peakAtCoolant);
    }

    // --- display ---
    property int  nightlight: 0        // 0..100 night dimmer (0 = off)

    // --- TIRES (TPMS, IC7 firmware 6.03+) -----------------------------------
    //  The IC7 app provides a global "tpms" object from 6.03. Older firmware has no
    //  such object, so it is looked up safely: tp is null there and every tire
    //  reading falls back to "--". Tire order 0 FL, 1 FR, 2 RL, 3 RR.
    //  pressures[] are kPa gauge (-1 = no value yet), temperatures[] are deg C.
    //  The TIRES card takes over one corner gauge slot, like the PEAK card.
    property var tp: (typeof tpms !== 'undefined') ? tpms : null
    readonly property bool tpmsAvail: tp !== null && tp !== undefined
    readonly property bool tpmsLive:  tpmsAvail && tp.source !== "off"
    property int tireShow:       2     // 0 = OFF, 1 = ON, 2 = AUTO (only when TPMS data exists)
    property int tirePosition:   3     // slot: 1=top-left 2=top-right 3=bottom-left 4=bottom-right
    property int tirePressUnits: 0     // 0 = PSI, 1 = BAR
    property int tireTempUnits:  0     // 0 = deg C, 1 = deg F
    property int tireTempCold:  40     // deg C: tire shows the accent colour (cold) below this
    property int tireTempHot:   90     // deg C: orange (hot) above this; green in between
    readonly property bool showTires: tireShow === 1 || (tireShow === 2 && tpmsLive)
    readonly property real tireX: (tirePosition === 2 || tirePosition === 4) ? 612 : 12
    readonly property real tireY: (tirePosition === 1 || tirePosition === 2) ? 96  : 214
    readonly property bool tireAtOilPress: showTires && tirePosition === 1
    readonly property bool tireAtAfr:      showTires && tirePosition === 2
    readonly property bool tireAtOilTemp:  showTires && tirePosition === 3
    readonly property bool tireAtCoolant:  showTires && tirePosition === 4
    function tireOccupies(k) {
        return (k === "oilpress" && tireAtOilPress) || (k === "afr"     && tireAtAfr)
            || (k === "oiltemp"  && tireAtOilTemp)  || (k === "coolant" && tireAtCoolant);
    }
    // TIRES and PEAK in the same slot: TIRES wins (the menu skips taken slots)
    readonly property bool peakBlockedByTires: showTires && showPeak && tirePosition === peakGaugePosition
    readonly property color tireColOk:  "#00e640"
    readonly property color tireColHot: "#ff8800"
    function tireArr(name, i, def) {
        if (!root.tpmsAvail) return def;
        var a = root.tp[name];
        return (a && a.length > i && a[i] !== undefined) ? a[i] : def;
    }
    function tireTempBand(i) {    // -1 cold, 0 in window, 1 hot
        var c = tireArr("temperatures", i, 0);
        return c < root.tireTempCold ? -1 : (c > root.tireTempHot ? 1 : 0);
    }
    function tirePressText(i) {
        var kpa = tireArr("pressures", i, -1);
        if (!root.tpmsLive || kpa < 0) return "--";
        return root.tirePressUnits === 1 ? (kpa / 100).toFixed(2) : (kpa * 0.145038).toFixed(1);
    }
    function tireTempText(i) {
        if (!root.tpmsLive || tireArr("pressures", i, -1) < 0 || tireArr("statuses", i, 0) === 0) return "";
        var c = tireArr("temperatures", i, 0);
        return Math.round(root.tireTempUnits === 1 ? (c * 9/5 + 32) : c) + (root.tireTempUnits === 1 ? "\u00B0F" : "\u00B0C");
    }
    function fmtTireTemp(c) {
        return Math.round(root.tireTempUnits === 1 ? (c * 9/5 + 32) : c) + (root.tireTempUnits === 1 ? "\u00B0F" : "\u00B0C");
    }
    // next free slot for a card, skipping the slot the other card is using
    function nextSlot(cur, dir, taken) {
        var v = cur;
        for (var n = 0; n < 4; n++) { v = ((v - 1 + dir) % 4 + 4) % 4 + 1; if (v !== taken) return v; }
        return cur;
    }

    // accent colour assembled from the RGB scheme (CSS hex for the Canvas)
    function hx(n) { n = Math.max(0, Math.min(255, Math.round(n))); var s = n.toString(16); return (s.length < 2 ? "0" : "") + s; }
    readonly property string accent: "#" + hx(red) + hx(green) + hx(blue)
    // rpm-needle smoothing. The spring chases rpmDisplay toward the live rpm.
    // RPM DAMPING 1..10 sets the rpm-needle spring stiffness: 1 = snappiest
    // (tracks a throttle blip tightly), 10 = a calm, lazy gliding needle.
    // Geometric scale — each step multiplies stiffness by a constant ratio
    // (~0.63), so the *perceived* change is even across 1..10 instead of
    // bunching at the stiff end. Measured settle (step to 5000 rpm, to within
    // 2%), desktop sim — approximate, confirm feel on hardware:
    //    damp  spring  settle        damp  spring  settle
    //     1     55.0   ~25 ms         6      5.2   ~175 ms
    //     2     34.4   ~50 ms         7      3.3   ~300 ms
    //     3*    21.5   ~75 ms         8      2.0   ~475 ms
    //     4     13.4   ~100 ms        9      1.3   ~900 ms
    //     5      8.4   ~150 ms        10     0.8   ~1400 ms
    //   (* = default)
    readonly property real springVal: 55.0 * Math.pow(0.8 / 55.0, (Math.max(1, Math.min(10, rpmDamp)) - 1) / 9.0)

    // ---- bundled UI font ---------------------------------------------------
    // The IC7's Qt does not alias the generic "sans-serif" to a sans font (it
    // falls back to a serif), so we ship DejaVu Sans and use it explicitly.
    FontLoader { id: uiFontR; source: "assets/DejaVuSans.ttf"
        onStatusChanged: if (status === FontLoader.Ready) root.fontsReady() }
    FontLoader { id: uiFontB; source: "assets/DejaVuSans-Bold.ttf"
        onStatusChanged: if (status === FontLoader.Ready) root.fontsReady() }
    // quoted family name for Canvas ctx.font; falls back until the font loads
    readonly property string ff: (uiFontR.status === FontLoader.Ready)
                                 ? ('"' + uiFontR.name + '"') : "sans-serif"
    // unquoted family name for QML Text elements (the ListView menu)
    readonly property string menuFont: (uiFontR.status === FontLoader.Ready)
                                       ? uiFontR.name : "sans-serif"
    function fontsReady() {
        if (typeof bg !== 'undefined') bg.requestPaint();
        // (the tach, readout layer and ListView menu are all item-based; their
        //  bindings re-render on their own when menuFont changes as the font
        //  loads — bg is the only canvas, so it is the only manual repaint)
    }

    // ---- decoded telltales (inputsdata bits) ------------------------------
    property bool tRace:     inputs & 0x800000
    property bool tSport:    inputs & 0x1000000
    property bool tLeft:     inputs & 0x40
    property bool tRight:    inputs & 0x80
    // The raw turn bits above track the car's flasher relay (i.e. the actual bulb).
    // Mirror that state directly so the dash telltale lights and darkens in sync
    // with the bulb. It's refreshed each 50 ms by the input poll below (the same
    // path the D-pad uses, robust on backends that don't emit change signals). No
    // dash-side blink timer is applied here, so there is only one blinker (the
    // relay) -- that both keeps them in phase and avoids the earlier beat that
    // dropped blinks.
    property bool tLeftActive:  false
    property bool tRightActive: false

    // ---- spring-damped rpm + animation clock ------------------------------
    property real rpmDisplay: 0
    // damping 0.55 settles fast with little overshoot (was 0.30 = bouncy/slow).
    readonly property real springDamp: 0.30 + springVal * 0.025   // paired to the stiffness: clean settle, ~no bounce across the range
    Behavior on rpmDisplay { SpringAnimation { spring: root.springVal; damping: root.springDamp; epsilon: 1 } }
    onRpmChanged: { rpmDisplay = rpm; if (rpm > peakRpm) peakRpm = rpm; }

    // ---- power-on self-test sweep ------------------------------------------
    //  On boot, sweep the tach 0 -> max -> 0 while every telltale and shift
    //  light is lit, then hand over to live data. `selfTest` gates the readouts
    //  so the sweep value (not the engine-off placeholder) is shown. rpmShown is
    //  what the tach, rpm number and shift lights read.
    property bool  selfTest: true
    property real  sweepRpm: 0
    property real  settle:   0   // 0 = showing the swept value, 1 = eased onto live
    // during the test the tach sweeps up, then eases from the peak onto the live
    // value so nothing snaps when the test hands over to real data
    readonly property real rpmShown: selfTest ? (sweepRpm * (1 - settle) + rpmDisplay * settle) : rpmDisplay
    // 0..1 sweep progress; drives every bar during the power-on self-test
    readonly property real sweepFrac: Math.max(0, Math.min(1, sweepRpm / Math.max(1, rpmmax)))
    SequentialAnimation {
        id: bootSweep; running: false
        // sweep the tach + every bar up to full
        NumberAnimation { target: root; property: "sweepRpm"; from: 0; to: root.rpmmax; duration: 850; easing.type: Easing.OutCubic }
        PauseAnimation  { duration: 200 }
        // then ease everything from full down onto the real live values (no snap)
        NumberAnimation { target: root; property: "settle";   from: 0; to: 1;            duration: 700; easing.type: Easing.InOutCubic }
        ScriptAction    { script: root.selfTest = false }
    }

    // ---- fuel-bar damping --------------------------------------------------
    //  Tank fuel sloshes under cornering / braking / hills, so the bar is eased
    //  toward the live reading with a velocity limit: rapid slosh averages out
    //  because the bar can only move so fast and the transient targets cancel.
    //  FUEL DAMP 0 = raw/instant; 1 = light (settles in ~1-2s) ... 9 = heavy
    //  (slow glide, ~8-10s, ignores transient slosh). fuelLevel is what every
    //  fuel readout reads (bar fill, low-fuel colour, pump telltale).
    readonly property real fuelVel: Math.max(8.0, 75.0 - (fuelDamp - 1) * 8.0)   // %/sec for damp 1..9
    property real fuelDisplay: 0
    Behavior on fuelDisplay { SmoothedAnimation { velocity: root.fuelVel } }
    // ---- trimmed-mean (median-window) fuel filter --------------------------
    //  Ring buffer of raw samples, sorted each tick; only the CENTER slice is
    //  averaged, so slosh spikes/dropouts sort to the ends and get discarded
    //  (no matching opposite transient needed to cancel them). fuelDamp sets the
    //  window: 0 = raw/off, 1 -> 6 samples (~1.5s) ... 9 -> 30 (~7.5s). The
    //  filtered value feeds the smooth glide above.
    property var  fuelBuf: []
    readonly property int fuelWin: (fuelDamp <= 0) ? 1 : (3 + fuelDamp * 3)
    property real fuelFiltered: 0
    function fuelSampleTick() {
        if (fuelDamp <= 0) return;                             // raw mode: filter idle
        var b = root.fuelBuf;
        b.push(root.fuel);
        while (b.length > root.fuelWin) b.shift();
        root.fuelBuf = b;
        var n = b.length;
        var a = b.slice().sort(function(x, y){ return x - y; });
        var center = Math.max(1, Math.round(n * 0.4));   // keep ~40% of the window
        var trim = Math.floor((n - center) / 2);         // drop the low/high ends
        var sum = 0, cnt = 0;
        for (var i = trim; i < n - trim; i++) { sum += a[i]; cnt++; }
        root.fuelFiltered = cnt > 0 ? sum / cnt : a[Math.floor(n / 2)];
    }
    Timer { interval: 250; repeat: true; running: root.fuelDamp > 0; onTriggered: root.fuelSampleTick() }
    onFuelFilteredChanged: fuelDisplay = fuelFiltered
    readonly property real fuelLevel: (fuelDamp <= 0) ? fuel : fuelDisplay
    // fuel bar fill fraction — follows the self-test sweep, else the live level
    readonly property real fuelBarFrac: selfTest ? (sweepFrac * (1 - settle) + (fuelLevel / 100) * settle) : fuelLevel / 100

    // Rev-lag debug overlay: set true to compare raw vs smoothed rpm when
    // tuning a dash's needle response. Off for normal use.
    property bool showRawRpm: false
    // Raw-sensor overlay: set true to see the RAW values the host sends, to
    // verify unit/scale assumptions (e.g. is oilpressuredata really PSI?). Off
    // for normal use.
    property bool showRawSensors: false

    // ---- repaint ----------------------------------------------------------
    //  The dash is declarative scene-graph nodes apart from the static `bg`
    //  canvas (chrome painted once). The tach ticks/glow, readouts, telltales
    //  and buttons update themselves through bindings — there is no per-frame
    //  canvas to pump. `bg` repaints only when a chrome-changing setting (rpm
    //  scale, side-gauge units) changes; those handlers live just below.

    // ---- derived ----------------------------------------------------------
    property bool overrev: rpmShown >= rpmredline    // crossed the shift value
    // engine off / key-on-engine-off: rpm sits at 0 (a running engine idles well
    // above 0). Used to show a centred placeholder instead of a lone right-aligned
    // "0", which looks lost in the fixed-width box until the car starts.
    property bool engineOff: !selfTest && Math.round(rpmShown) < 1
    // RPM / Speed placement: false (default) keeps RPM big on top with speed
    // below; true swaps them. Each value keeps its own formatting (fixed-width
    // rpm, speed unit, engine-off dashes); only the slot it occupies changes.
    property bool placementSwap: false
    // Hide the 1k tach scale numbers when true (default false = shown).
    property bool hideTachNums: false
    // Hide the three shift lights below the tach when true (default false).
    property bool hideShiftLights: false
    property bool showModeButtons: false   // RACE/SPORT buttons hidden unless enabled (some models lack them)
    property int  vShift: 0                 // V-SHIFT: move whole dash up/down (tall-driver aid), +/-40px
    property int  speedShown: (speedunits === 0) ? speed : Math.round(speed * 0.621371)   // same factor as ODO/TRIP
    property string gearLabel: {
        if ((root.inputs & 0x4000000) !== 0) return "R";   // reverse bit forces "R"
        switch (gearpos) {
            case 0: return "N"; case 9: return "P"; case 10: return "R";
            default: return (gearpos >= 1 && gearpos <= 8) ? String(gearpos) : "N";
        }
    }

    // ---- side-gauge helpers (one set per 'kind'; called from the declarative
    //  delegates below). Each reads live root.* values, so the QML bindings that
    //  call them update automatically when a reading or setting changes — no
    //  canvas repaint involved.
    function gaugeShown(k) {
        return k === "oiltemp" ? showOilTemp : k === "oilpress" ? showOilPress
             : k === "afr"     ? showAfr     : showCoolant;
    }
    function gaugeLabel(k) {
        return k === "oiltemp" ? tempName : k === "oilpress" ? "OIL PRESS"
             : k === "afr"     ? "AFR"      : "COOLANT";
    }
    function gaugeWarn(k) {
        if (k === "oiltemp")  return oiltemp  >= oilTempHigh;
        if (k === "oilpress") return (!engineOff && oilPressShown <= oilPressLow) || oilPressShown >= oilPressHigh;
        if (k === "afr")      { var l = afr / 14.7; return l < afrLow || l > afrHigh; }
        return watertemp >= coolantHigh;   // coolant
    }
    function gaugeFrac(k) {
        var f;
        if (k === "oiltemp")       f = (oiltemp  - oilTempLow)  / Math.max(1, oilTempHigh  - oilTempLow);
        else if (k === "oilpress") f = (oilPressShown - oilPressLow) / Math.max(1, oilPressHigh - oilPressLow);
        else if (k === "afr")    { var l = afr / 14.7; f = (l - afrLow) / Math.max(0.001, afrHigh - afrLow); }
        else                       f = (watertemp - coolantLow) / Math.max(1, coolantHigh - coolantLow);
        return Math.max(0, Math.min(1, f));
    }
    function gaugeVal(k) {
        if (k === "oiltemp")  return String(Math.round(oilTempUnits === 0 ? oiltemp : oiltemp * 9/5 + 32));
        if (k === "oilpress") return oilPressUnits === 0 ? String(Math.round(oilPressShown)) : (oilPressShown / 14.5038).toFixed(1);
        if (k === "afr")      return afrSource === 0 ? afrShown.toFixed(1) : afrShown.toFixed(2);
        return String(Math.round(tempunits === 0 ? watertemp : watertemp * 9/5 + 32));   // coolant
    }
    function gaugeUnit(k) {
        if (k === "oiltemp")  return oilTempUnits  === 0 ? "\u00B0C" : "\u00B0F";
        if (k === "oilpress") return oilPressUnits === 0 ? "PSI" : "BAR";
        if (k === "afr")      return afrSource === 1 ? "\u03BB" : "";
        return tempunits === 0 ? "\u00B0C" : "\u00B0F";   // coolant
    }

    // odo/trip distance conversion (km native -> selected unit)
    readonly property int distUnitsEff: (distunits === 2) ? speedunits : distunits   // AUTO (2) follows the speed unit
    readonly property real distFactor: (distUnitsEff === 0) ? 1.0 : 0.621371
    readonly property string distUnit: (distUnitsEff === 0) ? " km" : " mi"

    // =======================================================================
    //  THE GAUGE — split into a STATIC background layer (repainted only when a
    //  setting changes) and a DYNAMIC foreground layer (repainted ~30x/s). The
    //  static bezel, baseline ticks, number labels, centre disc and side-gauge
    //  panel boxes are rasterised once; only the moving bits redraw per frame.
    // =======================================================================

    // repaint the static layer when geometry/colour-defining settings change
    onRpmredlineChanged: bg.requestPaint()
    onRpmmaxChanged:     bg.requestPaint()
    // hiding/showing a side gauge changes the static panel boxes, so repaint bg
    onOilTempUnitsChanged:  bg.requestPaint()
    onOilPressUnitsChanged: bg.requestPaint()
    onTempunitsChanged:     bg.requestPaint()
    onAfrSourceChanged:     bg.requestPaint()
    onHideTachNumsChanged:  bg.requestPaint()
    onSelfTestChanged:      bg.requestPaint()
    onShowPeakGaugeChanged:     bg.requestPaint()
    onPeakGaugePositionChanged: bg.requestPaint()
    onShowTiresChanged:         bg.requestPaint()
    onTirePositionChanged:      bg.requestPaint()

    property bool blinkOn: true          // moved to root (was inside dashView)

    // ---- live dash view (wrapped so the settings page can show a preview) --
    Item {
        id: dashView
        anchors.fill: parent
        Item {
            id: dashShift
            anchors.fill: parent
            transform: Translate { y: root.vShift }   // V-SHIFT lives here so the live preview shows it too

    // ---- STATIC layer ------------------------------------------------------
    Canvas {
        id: bg
        anchors.fill: parent
        antialiasing: true
        renderStrategy: Canvas.Cooperative

        readonly property real cx: 400
        readonly property real cy: 212
        readonly property real gaugeR: 192
        function ang(rpm) {
            var deg = 140 + (Math.max(0, Math.min(root.rpmmax, rpm)) / root.rpmmax) * 260;
            return deg * Math.PI / 180;
        }

        onPaint: {
            var ctx = getContext("2d");
            ctx.clearRect(0, 0, width, height);
            ctx.fillStyle = "#05070d"; ctx.fillRect(0, 0, width, height);   // backdrop
            ctx.fillStyle = "#0a1326"; ctx.fillRect(0, 366, width, 44);     // bottom bar
            drawTachStatic(ctx);     // bezel + baseline ticks
            drawCentreStatic(ctx);   // inner disc + gear pill + divider
            drawTachNumbers(ctx);    // 1k scale labels (on top of the disc)
            if (root.showOilPress || root.peakAtOilPress || root.tireAtOilPress || root.selfTest) box(ctx, 12,  96, 176, 104);   // side boxes (hidden when
            if (root.showOilTemp  || root.peakAtOilTemp || root.tireAtOilTemp || root.selfTest) box(ctx, 12, 214, 176, 104);   // their unit is OFF); a slot
            if (root.showAfr      || root.peakAtAfr || root.tireAtAfr || root.selfTest) box(ctx, 612, 96, 176, 104);   // also keeps its box when the
            if (root.showCoolant  || root.peakAtCoolant || root.tireAtCoolant || root.selfTest) box(ctx, 612, 214, 176, 104);  // PEAK card occupies it
        }

        function drawTachStatic(ctx) {
            var bandOut = gaugeR - 6, bandIn = gaugeR - 46;
            ctx.lineWidth = 7; ctx.strokeStyle = "#7486aa";   // outer ring — brightened for sun
            ctx.beginPath(); ctx.arc(cx, cy, gaugeR + 4, 0, Math.PI * 2); ctx.stroke();
            // baseline (unlit) ticks every 100 rpm
            for (var v = 0; v <= root.rpmmax; v += 100) {
                var a = ang(v), major = (v % 1000 === 0), redZone = (v >= root.rpmredline);
                var ro = bandOut, ri = major ? bandIn - 4 : bandIn + 10;
                ctx.strokeStyle = redZone ? "#cc6666" : "#94a8cc";   // baseline ticks — brightened for sun
                ctx.lineWidth = major ? 4 : 3;
                ctx.beginPath();
                ctx.moveTo(cx + ri * Math.cos(a), cy + ri * Math.sin(a));
                ctx.lineTo(cx + ro * Math.cos(a), cy + ro * Math.sin(a));
                ctx.stroke();
            }
        }

        // 1k scale labels — drawn on TOP of the centre disc (see onPaint order)
        function drawTachNumbers(ctx) {
            if (root.hideTachNums) return;
            ctx.font = "bold 23px " + root.ff; ctx.textAlign = "center"; ctx.textBaseline = "middle";
            var rLbl = gaugeR - 70;   // pulled in so the numbers clear the major tick lines
            for (var n = 0; n * 1000 <= root.rpmmax; n++) {
                var an = ang(n * 1000);
                ctx.fillStyle = (n * 1000 >= root.rpmredline) ? "#ff6a6a" : "#e9eefb";
                ctx.fillText(String(n), cx + rLbl * Math.cos(an), cy + rLbl * Math.sin(an));
            }
        }

        function drawCentreStatic(ctx) {
            ctx.fillStyle = "#0a0f1a";
            ctx.beginPath(); ctx.arc(cx, cy, gaugeR - 52, 0, Math.PI * 2); ctx.fill();
            // gear pill background
            rr(ctx, cx - 44, cy - 96, 88, 46, 10); ctx.fillStyle = "#11182a"; ctx.fill();
            rr(ctx, cx - 44, cy - 96, 88, 46, 10); ctx.strokeStyle = "#8ea3c7"; ctx.lineWidth = 2; ctx.stroke();
            // divider under the rpm readout
            ctx.strokeStyle = "#5f7093"; ctx.lineWidth = 2;
            ctx.beginPath(); ctx.moveTo(cx - 96, cy + 22); ctx.lineTo(cx + 96, cy + 22); ctx.stroke();
        }

        function box(ctx, x, y, w, h) {
            rr(ctx, x, y, w, h, 12); ctx.fillStyle = "rgba(10,16,28,0.72)"; ctx.fill();
            rr(ctx, x, y, w, h, 12); ctx.strokeStyle = "rgba(155,185,230,0.55)"; ctx.lineWidth = 2; ctx.stroke();
        }
        // rounded-rect path using quadraticCurveTo (arcTo is unreliable on the
        // IC7's Qt 5.12 paint engine; radius is clamped so tiny rects stay valid)
        function rr(ctx, x, y, w, h, r) {
            r = Math.min(r, w / 2, h / 2);
            ctx.beginPath();
            ctx.moveTo(x + r, y);
            ctx.lineTo(x + w - r, y);            ctx.quadraticCurveTo(x + w, y, x + w, y + r);
            ctx.lineTo(x + w, y + h - r);        ctx.quadraticCurveTo(x + w, y + h, x + w - r, y + h);
            ctx.lineTo(x + r, y + h);            ctx.quadraticCurveTo(x, y + h, x, y + h - r);
            ctx.lineTo(x, y + r);                ctx.quadraticCurveTo(x, y, x + r, y);
            ctx.closePath();
        }
    }

    // ---- TACH layer (declarative, GPU-composited) --------------------------
    //  The lit ticks are a Repeater of Rectangles — one spoke per 100 rpm — each
    //  rotated to its angle and bound lit/unlit by rpmDisplay. As the needle
    //  moves, only the few ticks it crosses flip opacity; the scene graph
    //  composites that on the GPU. The soft glow is a wider, low-opacity sibling
    //  behind each lit tick; where the spokes are dense they merge into a band.
    //  Nothing in this layer rasterises on the CPU.
    //
    //  Geometry: centre (400,212), spokes run radius ri..186 (ri = 142 major /
    //  156 minor) over 140deg..400deg.
    Item {
        id: tachLit
        anchors.fill: parent

        property int tickCount: Math.floor(root.rpmmax / 100) + 1

        Repeater {
            model: tachLit.tickCount
            delegate: Item {
                readonly property int    v:        index * 100
                readonly property bool   major:    (v % 1000) === 0
                readonly property bool   redZone:  v >= root.rpmredline
                readonly property bool   lit:      v <= root.rpmShown + 30
                readonly property real   angleDeg: 140 + (v / Math.max(1, root.rpmmax)) * 260
                readonly property real   aRad:     angleDeg * Math.PI / 180
                readonly property real   ri:       major ? 142 : 156
                readonly property real   ro:       186
                readonly property real   rmid:     (ri + ro) / 2
                readonly property real   cxg:      400 + rmid * Math.cos(aRad)
                readonly property real   cyg:      212 + rmid * Math.sin(aRad)
                readonly property string litCol:   redZone ? "#ff2a2a" : (major ? "#bcd6ff" : root.accent)
                readonly property string glowCol:  root.overrev ? "#ef2a2a" : root.accent

                Rectangle {   // soft glow behind the tick (visible only when lit)
                    width: 16; height: parent.ro - parent.ri + 10; radius: 8
                    antialiasing: true
                    color: parent.glowCol
                    opacity: parent.lit ? 0.14 : 0
                    x: parent.cxg - width / 2; y: parent.cyg - height / 2
                    transformOrigin: Item.Center
                    rotation: parent.angleDeg + 90
                }
                Rectangle {   // sharp lit tick (overdraws the dim baseline on bg)
                    width: parent.major ? 4 : 2; height: parent.ro - parent.ri
                    antialiasing: true
                    color: parent.litCol
                    opacity: parent.lit ? 1 : 0
                    x: parent.cxg - width / 2; y: parent.cyg - height / 2
                    transformOrigin: Item.Center
                    rotation: parent.angleDeg + 90
                }
            }
        }
    }

    // ---- DYNAMIC readout layer (declarative) -------------------------------
    //  Was a full-screen Canvas re-rasterised whenever any digit changed. Now
    //  every readout is a scene-graph Text/Rectangle node bound to its value, so
    //  only the node that actually changed re-renders (on the GPU) — there is no
    //  CPU canvas rasterisation here at all. Panel-box chrome and the centre
    //  disc/pill stay on `bg`; this layer is the live content over them.
    //
    //  Note on positioning: Canvas text is BASELINE-anchored, QML Text is
    //  TOP-LEFT anchored, so each y subtracts the font ascent for that pixel
    //  size (DejaVu Sans: ascent ~= 0.93*size — 13@14, 14@15, 17@18, 36@38,
    //  49@52, 65@70). Centre/odo use middle-baseline, so they subtract height/2.
    Item {
        id: readouts
        anchors.fill: parent

        // ===== centre stack: gear / rpm / speed =====
        Text {   // gear — centred in the bg pill (centre 400,139)
            text: root.gearLabel; color: "#ffffff"
            font.family: root.menuFont; font.bold: true; font.pixelSize: 38
            x: 400 - width / 2; y: 141 - height / 2 - 1   // glyph optical centre -> pill centre (y139)
        }
        Text {
            id: rpmNum
            text: root.engineOff ? "\u2013\u2013\u2013\u2013" : String(Math.round(root.rpmShown / 10) * 10)
            color: root.engineOff ? "#566581"
                 : (root.overrev ? (root.blinkOn ? "#ff4040" : "#ff8a8a") : "#ffffff")
            font.family: root.menuFont; font.bold: true; font.pixelSize: root.placementSwap ? 48 : 54
            anchors.horizontalCenter: parent.horizontalCenter
            y: root.placementSwap ? (290 - 52) : (214 - 56)
        }

        // "RPM" tag — centered directly below the RPM number
        Text {
            id: rpmTag
            text: "RPM"
            color: root.engineOff ? "#566581" : (root.overrev ? "#ff5555" : root.accent)
            font.family: root.menuFont; font.bold: true; font.pixelSize: 14
            anchors.horizontalCenter: parent.horizontalCenter
            y: root.placementSwap ? 292 : 216
        }

        // Speed number — centered horizontally in its slot
        Text {
            id: spdNum
            text: root.engineOff ? "\u2013\u2013\u2013" : String(root.speedShown)
            color: root.engineOff ? "#566581" : "#ffffff"
            font.family: root.menuFont; font.bold: true; font.pixelSize: root.placementSwap ? 54 : 48
            anchors.horizontalCenter: parent.horizontalCenter
            y: root.placementSwap ? (214 - 56) : (290 - 52)
        }

        // Speed unit — centered directly below the speed number
        Text {
            id: spdUnit
            text: root.speedunits === 0 ? "km/h" : "mph"
            color: root.engineOff ? "#566581" : "#9fb2d0"
            font.family: root.menuFont; font.bold: true; font.pixelSize: 14
            anchors.horizontalCenter: parent.horizontalCenter
            y: root.placementSwap ? 216 : 292
        }

        // shift lights below speed: three red rings, completely hidden until
        // triggered. Each lights by its bit OR by calculation — when rpm crosses
        // a fraction of the SHIFT RPM (rpmredline) from settings, so they come on
        // progressively toward the shift point (90% / 95% / 100%) even if the host
        // never drives the bits. (opacity 0 keeps each slot reserved so the three
        // stay fixed in place.)
        Row {
            visible: !root.hideShiftLights
            anchors.horizontalCenter: parent.horizontalCenter
            y: 312; spacing: 16
            Repeater {
                model: [ { bit: 0x80000,  rpmFrac: 0.90 },
                         { bit: 0x100000, rpmFrac: 0.95 },
                         { bit: 0x200000, rpmFrac: 1.00 } ]   // shift 1 / 2 / 3
                Image {
                    source: "assets/shiftlight.png"
                    height: 22
                    width: implicitHeight > 0 ? 22 * implicitWidth / implicitHeight : 32
                    fillMode: Image.PreserveAspectFit
                    smooth: true; antialiasing: true
                    opacity: {
                        var lit = ((root.inputs & modelData.bit) !== 0)
                                  || (root.rpmShown >= root.rpmredline * modelData.rpmFrac);
                        if (!lit) return 0.0;
                        // past the shift point everything lit flashes "shift NOW"
                        return root.overrev ? (root.blinkOn ? 1.0 : 0.0) : 1.0;
                    }
                }
            }
        }

        // ===== four side mini-gauges (box chrome is on bg) =====
        Repeater {
            model: [
                { kind: "oiltemp",  bx: 12,  by: 214 },
                { kind: "oilpress", bx: 12,  by: 96  },
                { kind: "afr",      bx: 612, by: 96  },
                { kind: "coolant",  bx: 612, by: 214 }
            ]
            delegate: Item {
                id: cell
                x: modelData.bx; y: modelData.by; width: 176; height: 104
                visible: root.selfTest || (root.gaugeShown(modelData.kind) && !root.peakOccupies(modelData.kind) && !root.tireOccupies(modelData.kind))
                property bool   isRight: modelData.bx > 400
                property bool   warn:    root.gaugeWarn(modelData.kind)
                // engine-damage criticals flash (low oil pressure / coolant overtemp)
                property bool   critical:(modelData.kind === "oilpress" && !root.engineOff && root.oilPressShown <= root.oilPressLow)
                                      || (modelData.kind === "coolant"  && root.watertemp >= root.coolantHigh)
                property real   frac:    root.selfTest ? (root.sweepFrac * (1 - root.settle) + root.gaugeFrac(modelData.kind) * root.settle) : root.gaugeFrac(modelData.kind)
                property string valStr:  root.gaugeVal(modelData.kind)
                property string unitStr: root.gaugeUnit(modelData.kind)

                Text {   // label (baseline +16,+26)
                    text: root.gaugeLabel(modelData.kind)
                    color: cell.warn ? "#ff7777" : root.accent
                    font.family: root.menuFont; font.bold: true; font.pixelSize: 14
                    x: cell.isRight ? (parent.width - 16 - width) : 16; y: 26 - 13
                }
                Text {   // value (baseline +16,+64)
                    id: gVal
                    text: cell.valStr
                    color: cell.warn ? "#ff5050" : "#ffffff"
                    opacity: (cell.critical && !root.blinkOn) ? 0.25 : 1.0   // flash when critical
                    font.family: root.menuFont; font.bold: true; font.pixelSize: 38
                    x: cell.isRight ? (gUnit.visible ? (gUnit.x - width - 6) : (parent.width - 16 - width)) : 16; y: 64 - 36
                }
                Text {   // unit (right-justified on right-hand tiles)
                    id: gUnit
                    visible: cell.unitStr !== ""
                    text: cell.unitStr; color: "#9fb2d0"
                    font.family: root.menuFont; font.bold: true; font.pixelSize: 15
                    x: cell.isRight ? (parent.width - 16 - width) : (gVal.x + gVal.width + 8); y: 64 - 14
                }
                Rectangle { x: 16; y: 104 - 22; width: 144; height: 8; color: "#1a2336" }  // track
                Rectangle {   // fill (low..high), red when out of band
                    x: 16; y: 104 - 22; height: 8
                    width: cell.frac > 0 ? Math.max(6, 144 * cell.frac) : 0
                    color: (!root.selfTest && cell.warn) ? "#ff3b30" : root.accent
                }
            }
        }

        // ===== PEAK card (fills the oil-press slot when OIL PRESS UNIT = PEAK) =====
        // Box chrome is on bg (drawn when showPeak); this draws only the text. The
        // hero line (big) and secondary line (small) keep fixed positions; RPM/SPEED
        // SWAP just picks which metric sits on each, mirroring the centre readout.
        Item {
            id: peakCard
            x: root.peakX; y: root.peakY; width: 176; height: 104
            visible: root.showPeak && !root.peakBlockedByTires && !root.selfTest    // self-test runs the gauge sweep in this slot; PEAK takes over after
            Text {                                   // label (matches the gauge-box labels)
                text: "PEAK"; color: root.accent
                font.family: root.menuFont; font.bold: true; font.pixelSize: 14
                x: 16; y: 13
            }
            Column {                                 // one row per enabled peak metric; font auto-scales to fit
                x: 16; y: root.peakColY; width: 148; spacing: 1
                Repeater {
                    model: root.peakRows
                    delegate: Item {
                        width: 148; height: root.peakRowH
                        Text {
                            text: modelData.label; color: "#9fb2d0"
                            font.family: root.menuFont; font.bold: true; font.pixelSize: root.peakFont
                            anchors.left: parent.left; anchors.verticalCenter: parent.verticalCenter
                            width: 60; fontSizeMode: Text.HorizontalFit; minimumPixelSize: 8
                        }
                        Text {
                            text: modelData.text; color: "#ffffff"
                            font.family: root.menuFont; font.bold: true; font.pixelSize: root.peakFont
                            anchors.right: parent.right; anchors.verticalCenter: parent.verticalCenter
                            horizontalAlignment: Text.AlignRight; width: 84
                            fontSizeMode: Text.HorizontalFit; minimumPixelSize: 9
                        }
                    }
                }
            }
        }

        // ===== TIRES card (TPMS) — takes a corner slot like the PEAK card =====
        // Top-down car, a tire at each corner, pressure + temp beside it. Tire colour
        // by temperature: accent cold, green in the window, orange hot (dimmed while
        // last-known); grey = sensor not heard, flashing red = pressure alarm, yellow
        // edge + small battery icon = sensor battery low (CAN receiver only).
        // Car outline flashes amber on the IC7 TPMS warning.
        Item {
            id: tireCard
            x: root.tireX; y: root.tireY; width: 176; height: 104
            visible: root.showTires && !root.selfTest
            Text {
                text: "TIRES"; color: root.accent
                font.family: root.menuFont; font.bold: true; font.pixelSize: 14
                x: 16; y: 13
            }
            Text {
                text: root.tirePressUnits === 1 ? "BAR" : "PSI"; color: "#9fb2d0"
                font.family: root.menuFont; font.bold: true; font.pixelSize: 12
                x: parent.width - 16 - width; y: 14
            }
            Rectangle {   // car body
                id: tireCar
                x: 75; y: 34; width: 26; height: 62; radius: 9
                color: "#0a1326"
                border.color: (root.tpmsLive && root.tp.warning && root.blinkOn) ? "#ffaa00" : "#2a3a58"
                border.width: 1.5
                Rectangle { x: 5; y: 12; width: 16; height: 9; radius: 2; color: "#1a2a46" }   // windscreen
                Rectangle { x: 5; y: 46; width: 16; height: 6; radius: 2; color: "#141f36" }   // rear screen
                Text {
                    anchors.horizontalCenter: parent.horizontalCenter; y: 24
                    visible: !root.tpmsLive
                    text: "NO\nTPMS"; horizontalAlignment: Text.AlignHCenter; lineHeight: 0.85
                    color: "#566581"; font.family: root.menuFont; font.bold: true; font.pixelSize: 7
                }
            }
            Repeater {
                model: 4
                Item {
                    readonly property bool isRight: index % 2 === 1
                    readonly property bool isRear:  index >= 2
                    readonly property int  st:  root.tireArr("statuses", index, 0)
                    readonly property bool alarm: root.tpmsLive && root.tireArr("alarms", index, 0) > 0
                    // sensor battery low is only reported by the CAN receiver
                    readonly property bool lowBatt: root.tpmsLive && root.tp.source === "can"
                                                    && root.tireArr("lowBatteries", index, false) === true
                    readonly property bool hasP: root.tpmsLive && root.tireArr("pressures", index, -1) >= 0
                    readonly property int  band: hasP ? root.tireTempBand(index) : 0
                    readonly property color tempCol: band < 0 ? root.accent : (band > 0 ? root.tireColHot : root.tireColOk)
                    readonly property color stateCol:
                        !root.tpmsLive ? "#1a2336"
                        : alarm        ? "#ff3344"
                        : st === 3     ? "#4a5a6c"
                        : !hasP        ? "#1a2336"
                        :                tempCol
                    readonly property color textCol:
                        alarm ? "#ff5050" : (st === 3 ? "#5f7389" : (st === 1 ? "#9fb2d0" : "#ffffff"))
                    Rectangle {   // tire
                        x: parent.isRight ? 99 : 69
                        y: parent.isRear ? 72 : 39
                        width: 8; height: 19; radius: 2
                        color: parent.stateCol
                        border.color: parent.lowBatt ? "#ffcc00" : "transparent"
                        border.width: parent.lowBatt ? 1.5 : 0
                        opacity: (parent.alarm && !root.blinkOn) ? 0.35 : ((parent.st === 1 && !parent.alarm) ? 0.55 : 1.0)
                    }
                    Text {   // pressure
                        x: parent.isRight ? 112 : 6; width: 56
                        y: parent.isRear ? 66 : 32
                        horizontalAlignment: parent.isRight ? Text.AlignLeft : Text.AlignRight
                        text: root.tirePressText(index)
                        color: parent.hasP ? parent.textCol : "#566581"
                        font.family: root.menuFont; font.bold: true; font.pixelSize: 17
                    }
                    Item {   // low sensor battery: small yellow battery on the temp line, outer edge
                        visible: parent.lowBatt
                        x: parent.isRight ? 154 : 8
                        y: (parent.isRear ? 85 : 51) + 3
                        width: 14; height: 7
                        Rectangle { x: 0; y: 0; width: 12; height: 7; radius: 1; color: "transparent"
                                    border.color: "#ffcc00"; border.width: 1.5 }               // body
                        Rectangle { x: 12; y: 2; width: 2; height: 3; color: "#ffcc00" }        // nub
                        Rectangle { x: 2; y: 2; width: 2; height: 3; color: "#ffcc00" }         // low charge
                    }
                    Text {   // temperature
                        x: parent.isRight ? 112 : 6; width: 56
                        y: parent.isRear ? 85 : 51
                        horizontalAlignment: parent.isRight ? Text.AlignLeft : Text.AlignRight
                        text: root.tireTempText(index)
                        color: parent.alarm ? "#ff7777" : (parent.st === 3 ? "#5f7389"
                               : (parent.band < 0 ? root.accent : (parent.band > 0 ? "#ffaa44" : "#9fb2d0")))
                        font.family: root.menuFont; font.bold: true; font.pixelSize: 11
                    }
                }
            }
        }

        // ===== battery readout (bottom bar, left) =====
        Item {
            id: bat
            property bool  warn: root.batteryShown < root.batteryLow || root.batteryShown > root.batteryHigh
            property color col:  (!root.selfTest && warn) ? "#ff5050" : root.accent
            readonly property real realLvl: Math.max(0, Math.min(1, (root.batteryShown - root.batteryLow)
                                 / Math.max(0.1, root.batteryHigh - root.batteryLow)))
            property real  lvl:  root.selfTest ? (root.sweepFrac * (1 - root.settle) + realLvl * root.settle) : realLvl
            // 16 px tall, left edge on the side cards' outer edge (x 12)
            Rectangle { x: 12; y: 380; width: 24; height: 16; color: "transparent"
                        border.color: bat.col; border.width: 2 }           // body
            Rectangle { x: 36; y: 385; width: 3;  height: 6;  color: bat.col }   // nub
            Rectangle { x: 14; y: 382; width: 20 * bat.lvl; height: 12; color: bat.col }  // level
            Text {   // "13.8V" (italic, canvas middle-baseline at 62,387)
                id: vText
                text: root.batteryShown.toFixed(1) + "V"
                color: bat.warn ? "#ff7777" : "#ffffff"
                // sized to the battery icon (16 px tall) and centred on it
                font.family: root.menuFont; font.bold: true; font.italic: true; font.pixelSize: 22
                x: 50; y: 388 - height / 2 + 1
            }
            Image {   // SERVICE wrench, right of the voltage. Hidden (not dimmed)
                      // unless the SERVICE bit (0x400000) is tripped.
                visible: root.selfTest || (root.inputs & 0x400000) !== 0
                source: "assets/service.png"
                height: 26
                width: implicitHeight > 0 ? 26 * implicitWidth / implicitHeight : 22
                fillMode: Image.PreserveAspectFit; smooth: true; antialiasing: true
                x: vText.x + vText.width + 16
                y: 388 - height / 2
            }
        }

        // ===== fuel bar (bottom bar, right): 12 segments =====
        // 16 px tall like the battery icon; right edge on the side cards' outer edge (x 788)
        Rectangle { x: 622; y: 380; width: 166; height: 16; color: "#1a2336" }   // track bg
        Repeater {
            model: 12
            delegate: Rectangle {
                x: 622 + index * 14; y: 380; width: 12; height: 16      // same 16 px as the battery icon
                color: (index < Math.round(root.fuelBarFrac * 12))
                       ? ((!root.selfTest && root.fuelLevel < root.fuelLow) ? "#ff4444" : "#35d84a")
                       : "#26314a"
            }
        }

        // ===== odo (lower-left) / trip (lower-right), always level; the
        //       RACE/SPORT buttons, when shown, sit above the fuel bar =====
        Text {
            text: "ODO " + Math.floor(root.odometer * root.distFactor) + root.distUnit
            color: "#c9d6ee"; font.family: root.menuFont; font.bold: true; font.pixelSize: 13
            // ODO lower-left, level with TRIP (the left side has no mode buttons,
            // so it stays at this height and clears the ECU status line below)
            x: 12; y: 438 - height / 2 - 1
        }
        Text {
            text: "TRIP " + (Math.floor(root.tripmeter * root.distFactor * 10) / 10).toFixed(1) + root.distUnit
            color: "#c9d6ee"; font.family: root.menuFont; font.bold: true; font.pixelSize: 13
            x: 788 - width; y: 438 - height / 2 - 1
        }
    }


    // ====================================================================
    //  TELLTALES — icon set (assets/*.png), lit from inputsdata bits
    // ====================================================================
    Timer { interval: 420; repeat: true; running: true
            onTriggered: root.blinkOn = !root.blinkOn }
    // Battery readout debounce: raw volts jitter ~0.02 V and flip the shown tenth
    // (14.1<->14.2) every frame, reading as flicker. Only move the displayed value
    // once the live reading has drifted clearly past it (0.08 V deadband), sampled
    // a few times a second.
    Timer {
        interval: 400; repeat: true; running: true
        onTriggered: {
            if (root.batteryShown === 0 || Math.abs(root.battery - root.batteryShown) >= 0.08)
                root.batteryShown = root.battery;
        }
    }

    Image {   // fuel pump icon: white (fuel.png) normally, red warning
              // (fuel_level_warning.png) once the level drops below FUEL LOW
        source: root.fuelLevel < root.fuelLow ? "assets/fuel_level_warning.png"
                                              : "assets/fuel.png"
        height: 19                                   // glyph 16 px, matching the battery icon
        x: 622 - 11 - width; y: 388 - height/2       // same 11 px gap as battery -> voltage
        fillMode: Image.PreserveAspectFit; smooth: true
        opacity: root.fuelLevel < root.fuelLow ? 1.0 : 0.85
    }

    Row {   // telltale row, centred across the dash
        x: Math.round((800 - width) / 2); y: 417; spacing: 10   // 10 px keeps the row clear of ODO/TRIP
        Repeater {
            model: [
                { src: "high_beam",            bit: 0x10 },
                { src: "sidelight",            bit: 0x800 },     // sidelights (green)
                { src: "rear_fog",             bit: 0x08 },      // rear fog (amber)
                { src: "brake_warning",        bit: 0x8000100 },   // brake | handbrake
                { src: "oil_pressure_warning", bit: 0x200 },
                { src: "battery_warning",      bit: 0x02 },
                { src: "seatbelt_warning",     bit: 0x400 },
                { src: "abs_warning",          bit: 0x20000 },
                { src: "tc_warning",           bit: 0x10000 },    // traction control (amber)
                { src: "mil_warning",          bit: 0x40000 },
                { src: "airbag_warning",       bit: 0x8000 },
                { src: "door_open",            bit: 0x4000 }
            ]
            Item {
                id: ttCell
                height: 26
                width: ttImg.width
                readonly property bool isTc:  modelData.src === "tc_warning"
                readonly property bool tcOff: (root.inputs & 0x10000000) !== 0   // TC OFF bit
                Image {
                    id: ttImg
                    source: "assets/" + modelData.src + ".png"
                    height: 26
                    // Size to the glyph's true width (capped at 40) so the Row
                    // gives every icon the same 12px gap.
                    width: Math.min(40, implicitHeight > 0 ? 26 * implicitWidth / implicitHeight : 36)
                    fillMode: Image.PreserveAspectFit
                    smooth: true; antialiasing: true
                    // lit when its bit is set; the TC symbol also lights when TC
                    // is switched OFF, so the OFF tag sits on a lit icon
                    opacity: (root.selfTest || (root.inputs & modelData.bit) || (ttCell.isTc && ttCell.tcOff)) ? 1.0 : 0.25
                }
                Rectangle {   // dark backing so "OFF" reads over the amber symbol
                    visible: ttCell.isTc && ttCell.tcOff
                    anchors.centerIn: ttImg
                    width: offTxt.implicitWidth + 4; height: offTxt.implicitHeight + 1; radius: 2
                    color: "#000000"; opacity: 0.6
                }
                Text {   // small "OFF" across the traction icon when TC is disabled
                    id: offTxt
                    visible: ttCell.isTc && ttCell.tcOff
                    anchors.centerIn: ttImg
                    text: "OFF"; color: "#ffffff"
                    font.family: root.menuFont; font.bold: true; font.pixelSize: 9
                }
            }
        }
    }

    // ECU ASCII status line (CAN canasciidata), lower-left below the telltales.
    // This is a cycling status line: the ECU rotates DISTINCT messages through it
    // (FAULT, TPMS, LTC, SLIP%, ...) and also flashes misaligned fragments
    // ("AULT FAULT"), lone partials ("LT", single letters) and empty pulses.
    // Pipeline: (1) canAsciiStr collapses each value's own repetition/partials;
    // (2) a 120 ms settle accepts a value only after it holds steady that long, so
    // single-frame blips never reach the screen while a message the ECU rests on
    // shows. Each settled message REPLACES the previous (no accumulation). An empty
    // value arms a 3 s timer; 3 s of continuous quiet blanks the line.
    // (3) Nuisance pattern: "TPMS" followed by a (repeating) "FAULT" is ONE occurrence
    // -- the FAULT keeps re-showing until the next TPMS. Occurrences are tallied
    // cumulatively (repeats or other text in between do NOT reset the count). After
    // canAsciiSuppressAfter occurrences this power cycle, the whole TPMS fault latches
    // off: the "TPMS" and the FAULTs that belong to it (the repeating "FAULT FAULT")
    // stop showing for the session. A FAULT that is NOT in a TPMS-fault context (no
    // preceding TPMS, or after other text such as "OIL FAULT" / "LTC") still shows.
    // Latch lives in memory only -> a power cycle restores it.
    Text {
        id: canAsciiText
        property string pending: root.canAsciiStr    // latest collapsed value
        property int canAsciiPairs: 0                 // TPMS->FAULT occurrences this power cycle (cumulative)
        property bool canAsciiAwaitFault: false       // last settled message was TPMS (next FAULT counts once)
        property bool canAsciiInFault: false          // inside a TPMS-fault context (its FAULTs repeat)
        property bool canAsciiHushed: false           // TPMS fault latched off for the session
        readonly property int canAsciiSuppressAfter: 5  // hush after this many TPMS->FAULT occurrences (0 = never)
        readonly property int canAsciiDwellMs: 900      // min ms a committed message holds before a non-higher-severity one may replace it
        onPendingChanged: canAsciiSettle.restart()    // debounce: ignore sub-120 ms blips
        visible: text.length > 0
        text: ""
        x: 28; y: 451
        width: 580; elide: Text.ElideRight
        color: "#ffcf6b"                              // amber ECU message
        font.family: root.menuFont; font.bold: true; font.pixelSize: 16
        Timer {
            id: canAsciiSettle
            interval: 120; repeat: false
            onTriggered: {
                var c = canAsciiText.pending;
                if (!c) {
                    canAsciiClearTimer.restart();             // empty -> arm blank
                } else {
                    var show = c;
                    if (c === "TPMS") {
                        if (canAsciiText.canAsciiSuppressAfter > 0
                            && canAsciiText.canAsciiPairs >= canAsciiText.canAsciiSuppressAfter)
                            canAsciiText.canAsciiHushed = true;          // enough occurrences -> latch off
                        canAsciiText.canAsciiAwaitFault = true;          // a FAULT may follow
                        canAsciiText.canAsciiInFault = true;             // entering the TPMS-fault context
                        if (canAsciiText.canAsciiHushed) show = "";
                    } else if (c === "FAULT") {
                        if (canAsciiText.canAsciiAwaitFault) {           // first FAULT after a TPMS = one occurrence
                            canAsciiText.canAsciiAwaitFault = false;
                            if (!canAsciiText.canAsciiHushed) canAsciiText.canAsciiPairs += 1;
                        }
                        if (canAsciiText.canAsciiHushed && canAsciiText.canAsciiInFault) show = "";   // hush repeating TPMS-fault FAULT
                        // a FAULT outside a TPMS-fault context keeps showing
                    } else {
                        canAsciiText.canAsciiAwaitFault = false;
                        canAsciiText.canAsciiInFault = false;            // other text ends the TPMS-fault context
                    }
                    // If the new value is just a space-stripped rotation of what is
                    // already on screen (host re-sent a no-separator repeat that the
                    // collapse reordered, e.g. "7% Slip" -> "Slip7%"), keep the version
                    // already shown rather than swapping to the reordered one.
                    if (show && canAsciiText.text && show !== canAsciiText.text
                        && root.canAsciiSameRotation(show, canAsciiText.text)) show = canAsciiText.text;
                    // Min on-screen dwell + severity hold (one gate). A fault-class
                    // message (sev 2) interrupts at once -- whether it replaces info
                    // or another fault -- so the TPMS/FAULT path is unchanged. Anything
                    // else (info) waits until the showing message has had its dwell, so
                    // a fast ECU rotation stays readable. Severity is only info=1 /
                    // fault=2 here, so "interrupt" reduces to "candidate is a fault".
                    // canAsciiDwell fires at dwell-end and re-runs this settle.
                    if (show && canAsciiText.text && show !== canAsciiText.text
                        && root.canAsciiSeverity(show) !== 2 && canAsciiDwell.running)
                        return;                              // hold current message through its dwell
                    canAsciiClearTimer.stop();
                    if (show !== canAsciiText.text) {
                        canAsciiText.text = show;
                        if (show) canAsciiDwell.restart(); else canAsciiDwell.stop();
                    }
                }
            }
        }
        Timer {
            id: canAsciiClearTimer
            interval: 3000; repeat: false
            onTriggered: { canAsciiText.text = ""; canAsciiText.canAsciiAwaitFault = false; canAsciiText.canAsciiInFault = false; }   // quiet ends the context
        }
        Timer {                                          // minimum on-screen dwell for a committed message
            id: canAsciiDwell
            interval: canAsciiText.canAsciiDwellMs; repeat: false
            onTriggered: canAsciiSettle.restart()        // re-evaluate the latest pending now the dwell elapsed
        }
    }

    Rectangle {   // RACE MODE button (above the fuel bar, under the lower-right card)
        x: 625; y: 328; width: 72; height: 28; radius: 5   // pair centred under the 176 px card
        visible: root.showModeButtons
        color: root.tRace ? "#2a1414" : "#161b28"
        border.color: root.tRace ? "#ff5555" : "#2a3550"; border.width: 1
        Column {
            anchors.centerIn: parent; spacing: 0
            Text { text: "RACE"; anchors.horizontalCenter: parent.horizontalCenter
                   color: root.tRace ? "#ff6666" : "#9fb2d0"; font.family: root.menuFont; font.bold: true; font.pixelSize: 13 }
            Text { text: "MODE"; anchors.horizontalCenter: parent.horizontalCenter
                   color: root.tRace ? "#ff6666" : "#9fb2d0"; font.family: root.menuFont; font.pixelSize: 8 }
        }
    }

    Rectangle {   // SPORT MODE button (inputsdata 0x1000000)
        x: 703; y: 328; width: 72; height: 28; radius: 5
        visible: root.showModeButtons
        color: root.tSport ? "#2a2410" : "#161b28"
        border.color: root.tSport ? "#ffb02f" : "#2a3550"; border.width: 1
        Column {
            anchors.centerIn: parent; spacing: 0
            Text { text: "SPORT"; anchors.horizontalCenter: parent.horizontalCenter
                   color: root.tSport ? "#ffc24d" : "#9fb2d0"; font.family: root.menuFont; font.bold: true; font.pixelSize: 13 }
            Text { text: "MODE"; anchors.horizontalCenter: parent.horizontalCenter
                   color: root.tSport ? "#ffc24d" : "#9fb2d0"; font.family: root.menuFont; font.pixelSize: 8 }
        }
    }

    Image {   // blinking left indicator
        source: "assets/left_indicator.png"
        x: 36; y: 18; height: 50; fillMode: Image.PreserveAspectFit
        smooth: true
        visible: root.tLeftActive
    }
    Image {   // blinking right indicator
        source: "assets/right_indicator.png"
        x: 718; y: 18; height: 50; fillMode: Image.PreserveAspectFit
        smooth: true
        visible: root.tRightActive
    }
    }   // end dashShift
        // ---- NIGHTLIGHT dimmer: inside dashView so the live preview shows it,
        //      but outside dashShift so V-SHIFT does not move it (full coverage)
        Rectangle {
            anchors.fill: parent
            color: "#000000"
            opacity: root.nightlight / 100 * 0.7
            visible: root.nightlight > 0
        }
    }   // ---- end dashView (live-preview source) --------------------------

    // =======================================================================
    //  SETTINGS — config file, D-pad, and the scrolling menu (single file)
    // =======================================================================
    // Config location is resolved at startup (resolveCfgPath): some IC7 builds
    // use /opt/Garw_IC7/..., others /opt/IC7/.... cfgPath holds the resolved path;
    // cfgCandidates is the search order (first existing config wins; on a fresh
    // unit the first directory that accepts a write wins).
    property string cfgPath: "/opt/IC7/screen_configs/gtdash_config.txt"
    readonly property var cfgCandidates: [
        "/opt/Garw_IC7/screen_configs/gtdash_config.txt",
        "/opt/IC7/screen_configs/gtdash_config.txt"
    ]
    FileIO {
        id: cfg
        // IC7 maps this to <dash>/screen_configs/gtdash_config.txt.
        source: root.cfgPath
        onError: console.log("GTDash FileIO: " + msg)
    }


    // config line order (one value per line). Keep load + save identical.
    // Returns true if a usable config was read, false if missing/empty.
    //
    // IC7 FileIO READ CONTRACT (verified on hardware): the reader returns ONE
    // line per open, and only the FIRST readopenfile() after each open works;
    // the index selects the line. So to read line i you must:
    //     openforreading(); var s = readopenfile(i); close();
    // i.e. re-open before every single line. Reading several lines in one open
    // returns only the first; that was the long-standing "won't read" bug.
    function rline(i) {
        var s = "";
        try { cfg.openforreading(); s = cfg.readopenfile(i); cfg.close(); }
        catch (e) { console.log("GTDash: read line " + i + " failed (" + e + ")"); }
        return s;
    }
    // Resolve cfgPath to the directory that exists on this unit (see cfgCandidates).
    // Prefer a candidate that already holds a readable config; otherwise pick the
    // first whose directory accepts a write (the write only sticks where the dir
    // exists). Runs once at startup, before loadConfig.
    function resolveCfgPath() {
        var i, s;
        for (i = 0; i < root.cfgCandidates.length; i++) {
            root.cfgPath = root.cfgCandidates[i];
            s = rline(0);
            if (s !== "" && s !== undefined && s !== null) return;   // existing config here
        }
        for (i = 0; i < root.cfgCandidates.length; i++) {
            root.cfgPath = root.cfgCandidates[i];
            saveConfig();                                            // seed defaults
            s = rline(0);
            if (s !== "" && s !== undefined && s !== null) return;   // write stuck -> dir exists
        }
        root.cfgPath = root.cfgCandidates[root.cfgCandidates.length - 1];   // fallback
    }
    function loadConfig() {
        function pI(s, def) { return (s !== "" && s !== undefined && s !== null) ? parseInt(s)   : def; }
        function pF(s, def) { return (s !== "" && s !== undefined && s !== null) ? parseFloat(s) : def; }
        // Config is "key=value" lines (any order, hand-editable). Read them into a
        // map; if none are found, fall back to the old positional format once so an
        // existing config migrates without losing settings (next save is key=value).
        var map = {}; var any = false;
        // IC7 FileIO is one-line-per-open (only the first readopenfile after each
        // open returns its line), so read each line via rline() -- which re-opens
        // per line -- instead of multiple reads inside one open. Reading in a single
        // open only returns line 0 on the device, dropping every other setting.
        for (var i = 0; i < 200; i++) {
            var ln = rline(i);
            if (ln === "" || ln === undefined || ln === null) break;
            var eq = String(ln).indexOf("=");
            if (eq > 0) { map[String(ln).substring(0, eq).trim()] = String(ln).substring(eq + 1).trim(); any = true; }
        }

        if (!any) {   // old positional format (or no config at all)
            var s0 = rline(0);
            if (s0 === "" || s0 === undefined || s0 === null || isNaN(parseFloat(s0))) return false;
            root.red=pI(rline(0),root.red); root.green=pI(rline(1),root.green); root.blue=pI(rline(2),root.blue);
            root.rpmredline=pI(rline(3),root.rpmredline); root.rpmmax=pI(rline(4),root.rpmmax); root.rpmDamp=pI(rline(5),root.rpmDamp);
            root.speedunits=pI(rline(6),root.speedunits); root.distunits=pI(rline(7),root.distunits);
            root.coolantHigh=pF(rline(8),root.coolantHigh); root.coolantLow=pF(rline(9),root.coolantLow); root.tempunits=pI(rline(10),root.tempunits);
            root.fuelHigh=pI(rline(11),root.fuelHigh); root.fuelLow=pI(rline(12),root.fuelLow); root.fuelDamp=pI(rline(13),root.fuelDamp);
            root.oilTempHigh=pF(rline(14),root.oilTempHigh); root.oilTempLow=pF(rline(15),root.oilTempLow); root.oilTempUnits=pI(rline(16),root.oilTempUnits);
            root.oilPressHigh=pF(rline(17),root.oilPressHigh); root.oilPressLow=pF(rline(18),root.oilPressLow); root.oilPressUnits=pI(rline(19),root.oilPressUnits);
            root.batteryHigh=pF(rline(20),root.batteryHigh); root.batteryLow=pF(rline(21),root.batteryLow);
            root.afrHigh=pF(rline(22),root.afrHigh); root.afrLow=pF(rline(23),root.afrLow); root.nightlight=pI(rline(24),root.nightlight);
            root.afrSource=pI(rline(25),root.afrSource); root.placementSwap=pI(rline(26),root.placementSwap?1:0)!==0;
            root.hideTachNums=pI(rline(27),root.hideTachNums?1:0)!==0; root.hideShiftLights=pI(rline(28),root.hideShiftLights?1:0)!==0;
            root.showPeakGauge=pI(rline(29),root.showPeakGauge?1:0)!==0; root.peakGaugePosition=pI(rline(30),root.peakGaugePosition);
            root.peakShowRpm=pI(rline(31),root.peakShowRpm?1:0)!==0; root.peakShowSpeed=pI(rline(32),root.peakShowSpeed?1:0)!==0;
            root.peakShowAfr=pI(rline(33),root.peakShowAfr?1:0)!==0; root.peakShowOilTemp=pI(rline(34),root.peakShowOilTemp?1:0)!==0;
            root.peakShowOilPress=pI(rline(35),root.peakShowOilPress?1:0)!==0; root.peakShowCoolant=pI(rline(36),root.peakShowCoolant?1:0)!==0;
            root.showModeButtons=pI(rline(37),root.showModeButtons?1:0)!==0; root.vShift=pI(rline(38),root.vShift);
            return true;
        }

        function g(k){ return map.hasOwnProperty(k) ? map[k] : ""; }
        root.red=pI(g("red"),root.red); root.green=pI(g("green"),root.green); root.blue=pI(g("blue"),root.blue);
        root.rpmredline=pI(g("rpmredline"),root.rpmredline); root.rpmmax=pI(g("rpmmax"),root.rpmmax); root.rpmDamp=pI(g("rpmDamp"),root.rpmDamp);
        root.speedunits=pI(g("speedunits"),root.speedunits); root.distunits=pI(g("distunits"),root.distunits);
        root.coolantHigh=pF(g("coolantHigh"),root.coolantHigh); root.coolantLow=pF(g("coolantLow"),root.coolantLow); root.tempunits=pI(g("tempunits"),root.tempunits);
        root.fuelHigh=pI(g("fuelHigh"),root.fuelHigh); root.fuelLow=pI(g("fuelLow"),root.fuelLow); root.fuelDamp=pI(g("fuelDamp"),root.fuelDamp);
        root.oilTempHigh=pF(g("oilTempHigh"),root.oilTempHigh); root.oilTempLow=pF(g("oilTempLow"),root.oilTempLow); root.oilTempUnits=pI(g("oilTempUnits"),root.oilTempUnits);
        root.tempInput=pI(g("tempInput"),root.tempInput)===1?1:0; root.altTempHigh=pF(g("altTempHigh"),root.altTempHigh); root.altTempLow=pF(g("altTempLow"),root.altTempLow);
        root.oilPressHigh=pF(g("oilPressHigh"),root.oilPressHigh); root.oilPressLow=pF(g("oilPressLow"),root.oilPressLow); root.oilPressUnits=pI(g("oilPressUnits"),root.oilPressUnits);
        root.batteryHigh=pF(g("batteryHigh"),root.batteryHigh); root.batteryLow=pF(g("batteryLow"),root.batteryLow);
        root.batteryOffset=Math.round(clamp(pF(g("batteryOffset"),root.batteryOffset),-2,2)*10)/10;
        root.afrHigh=pF(g("afrHigh"),root.afrHigh); root.afrLow=pF(g("afrLow"),root.afrLow); root.nightlight=pI(g("nightlight"),root.nightlight);
        root.afrSource=pI(g("afrSource"),root.afrSource); root.placementSwap=pI(g("placementSwap"),root.placementSwap?1:0)!==0;
        root.hideTachNums=pI(g("hideTachNums"),root.hideTachNums?1:0)!==0; root.hideShiftLights=pI(g("hideShiftLights"),root.hideShiftLights?1:0)!==0;
        root.showPeakGauge=pI(g("showPeakGauge"),root.showPeakGauge?1:0)!==0; root.peakGaugePosition=pI(g("peakGaugePosition"),root.peakGaugePosition);
        root.peakShowRpm=pI(g("peakShowRpm"),root.peakShowRpm?1:0)!==0; root.peakShowSpeed=pI(g("peakShowSpeed"),root.peakShowSpeed?1:0)!==0;
        root.peakShowAfr=pI(g("peakShowAfr"),root.peakShowAfr?1:0)!==0; root.peakShowOilTemp=pI(g("peakShowOilTemp"),root.peakShowOilTemp?1:0)!==0;
        root.peakShowOilPress=pI(g("peakShowOilPress"),root.peakShowOilPress?1:0)!==0; root.peakShowCoolant=pI(g("peakShowCoolant"),root.peakShowCoolant?1:0)!==0;
        root.showModeButtons=pI(g("showModeButtons"),root.showModeButtons?1:0)!==0; root.vShift=pI(g("vShift"),root.vShift);
        root.tireShow=clamp(pI(g("tireShow"),root.tireShow),0,2); root.tirePosition=clamp(pI(g("tirePosition"),root.tirePosition),1,4);
        root.tirePressUnits=pI(g("tirePressUnits"),root.tirePressUnits)===1?1:0; root.tireTempUnits=pI(g("tireTempUnits"),root.tireTempUnits)===1?1:0;
        root.tireTempCold=clamp(pI(g("tireTempCold"),root.tireTempCold),0,80); root.tireTempHot=clamp(pI(g("tireTempHot"),root.tireTempHot),root.tireTempCold+5,150);
        return true;
    }
    function saveConfig() {
        try {
            var a = [];
            a.push("red=" + root.red); a.push("green=" + root.green); a.push("blue=" + root.blue);
            a.push("rpmredline=" + root.rpmredline); a.push("rpmmax=" + root.rpmmax); a.push("rpmDamp=" + root.rpmDamp);
            a.push("speedunits=" + root.speedunits); a.push("distunits=" + root.distunits);
            a.push("coolantHigh=" + root.coolantHigh.toFixed(1)); a.push("coolantLow=" + root.coolantLow.toFixed(1)); a.push("tempunits=" + root.tempunits);
            a.push("fuelHigh=" + root.fuelHigh); a.push("fuelLow=" + root.fuelLow); a.push("fuelDamp=" + root.fuelDamp);
            a.push("oilTempHigh=" + root.oilTempHigh.toFixed(1)); a.push("oilTempLow=" + root.oilTempLow.toFixed(1)); a.push("oilTempUnits=" + root.oilTempUnits);
            a.push("tempInput=" + root.tempInput); a.push("altTempHigh=" + root.altTempHigh.toFixed(1)); a.push("altTempLow=" + root.altTempLow.toFixed(1));
            a.push("oilPressHigh=" + root.oilPressHigh.toFixed(1)); a.push("oilPressLow=" + root.oilPressLow.toFixed(1)); a.push("oilPressUnits=" + root.oilPressUnits);
            a.push("batteryHigh=" + root.batteryHigh.toFixed(1)); a.push("batteryLow=" + root.batteryLow.toFixed(1));
            a.push("batteryOffset=" + root.batteryOffset.toFixed(1));
            a.push("afrHigh=" + root.afrHigh.toFixed(2)); a.push("afrLow=" + root.afrLow.toFixed(2)); a.push("nightlight=" + root.nightlight);
            a.push("afrSource=" + root.afrSource); a.push("placementSwap=" + (root.placementSwap ? 1 : 0));
            a.push("hideTachNums=" + (root.hideTachNums ? 1 : 0)); a.push("hideShiftLights=" + (root.hideShiftLights ? 1 : 0));
            a.push("showPeakGauge=" + (root.showPeakGauge ? 1 : 0)); a.push("peakGaugePosition=" + root.peakGaugePosition);
            a.push("peakShowRpm=" + (root.peakShowRpm ? 1 : 0)); a.push("peakShowSpeed=" + (root.peakShowSpeed ? 1 : 0));
            a.push("peakShowAfr=" + (root.peakShowAfr ? 1 : 0)); a.push("peakShowOilTemp=" + (root.peakShowOilTemp ? 1 : 0));
            a.push("peakShowOilPress=" + (root.peakShowOilPress ? 1 : 0)); a.push("peakShowCoolant=" + (root.peakShowCoolant ? 1 : 0));
            a.push("showModeButtons=" + (root.showModeButtons ? 1 : 0)); a.push("vShift=" + root.vShift);
            a.push("tireShow=" + root.tireShow); a.push("tirePosition=" + root.tirePosition);
            a.push("tirePressUnits=" + root.tirePressUnits); a.push("tireTempUnits=" + root.tireTempUnits);
            a.push("tireTempCold=" + root.tireTempCold); a.push("tireTempHot=" + root.tireTempHot);
            cfg.open(); cfg.writetoopenfile(a.join("\n") + "\n"); cfg.close();
        } catch (e) { console.log("GTDash: could not write config (" + e + ")"); }
    }
    // First run: if no config is found, write the current defaults so the file
    // exists (FileIO does not create it on a read).
    Component.onCompleted: {
        // Tell the host firmware that warnings are handled locally, so it does
        // NOT draw its own warning-light bar over the dash. Hardware-only flag
        // (the property is absent in the desktop sim), so the write is guarded.
        if (root.d) { try { root.d.DISABLE_WARNING_OVERLAY = "YES_WARNINGS_HANDLED_LOCALLY"; } catch (e) {} }
        resolveCfgPath();        // pick /opt/Garw_IC7 vs /opt/IC7 (whichever exists on this unit)
        if (!loadConfig())
            saveConfig();
        root.fuelHigh   = clamp(root.fuelHigh, 50, 100);                  // old configs may hold 0
        root.rpmredline = clamp(root.rpmredline, 2000, root.rpmmax - 100);  // keep SHIFT under the LIMIT
        fuelDisplay = fuel;   // start the damped bar at the live level (no boot sweep)
        fuelFiltered = fuel;   // seed the trimmed-mean filter
        oilPressShown = oilpress;   // start oil pressure at live (boot self-test owns the boot sweep)
        bootSweep.start();    // power-on self-test sweep
    }

    // ---- D-pad (inputsdata bits via root.inputs; udp_packetdata fallback) --
    function udp()    { return (root.d && root.d.udp_packetdata !== undefined) ? root.d.udp_packetdata : 0; }
    function dUp()    { return ((root.inputs & 0x20) !== 0)       || ((udp() & 0x01) !== 0); }
    function dDown()  { return ((root.inputs & 0x2000) !== 0)     || ((udp() & 0x02) !== 0); }
    function dLeft()  { return ((root.inputs & 0x20000000) !== 0) || ((udp() & 0x04) !== 0); }
    function dRight() { return ((root.inputs & 0x40000000) !== 0) || ((udp() & 0x08) !== 0); }

    // ---- menu model --------------------------------------------------------
    property bool menuOpen: false
    property int  sel: 0
    property int  settingsRev: 0      // bumped on every value change -> ListView value cells re-read
    property real pulse: 0
    property bool pUp: false
    property bool pDown: false
    property bool pLeft: false
    property bool pRight: false
    property int  upHold: 0
    property int  downHold: 0
    property bool upArmed: false      // hold-to-ramp arms only after release
    property bool downArmed: false

    // every navigable row: {k: key, label: shown text}. Order = on-screen order.
    readonly property var itemsAll: [
        { k: "shift",  label: "SHIFT RPM" },
        { k: "limit",  label: "RPM LIMIT" },
        { k: "rdamp",  label: "RPM DAMPING" },
        { k: "red",    label: "RED" },
        { k: "green",  label: "GREEN" },
        { k: "blue",   label: "BLUE" },
        { k: "speed",  label: "SPEED UNIT" },
        { k: "dist",   label: "DIST UNIT" },
        { k: "chi",    label: "COOLANT HIGH" },
        { k: "clo",    label: "COOLANT LOW" },
        { k: "cun",    label: "COOLANT UNIT" },
        { k: "fhi",    label: "FUEL HIGH" },
        { k: "flo",    label: "FUEL LOW" },
        { k: "fdmp",   label: "FUEL DAMP" },
        { k: "otin",   label: "TEMP INPUT" },
        { k: "othi",   label: "HIGH" },       // these three are named after TEMP INPUT, see rowLabel()
        { k: "otlo",   label: "LOW" },
        { k: "otun",   label: "UNIT" },
        { k: "ophi",   label: "OIL PRESS HIGH" },
        { k: "oplo",   label: "OIL PRESS LOW" },
        { k: "opun",   label: "OIL PRESS UNIT" },
        { k: "bhi",    label: "BATTERY HIGH" },
        { k: "blo",    label: "BATTERY LOW" },
        { k: "boff",   label: "BATTERY OFFSET" },
        { k: "ahi",    label: "AFR HIGH" },
        { k: "alo",    label: "AFR LOW" },
        { k: "asrc",   label: "AFR SOURCE" },
        { k: "night",  label: "NIGHTLIGHT" },
        { k: "swap",   label: "RPM/SPEED SWAP" },
        { k: "pkon",   label: "SHOW PEAK GAUGE" },
        { k: "pkpos",  label: "PEAK POSITION" },
        { k: "pkrpm",  label: "PEAK: RPM" },
        { k: "pkspd",  label: "PEAK: SPEED" },
        { k: "pkafr",  label: "PEAK: AFR" },
        { k: "pkotm",  label: "PEAK: " },
        { k: "pkopr",  label: "PEAK: OIL PRESS" },
        { k: "pkcol",  label: "PEAK: COOLANT" },
        { k: "pkrst",  label: "RESET PEAKS" },
        { k: "tron",   label: "TIRES" },
        { k: "trpos",  label: "TIRE POSITION" },
        { k: "trpu",   label: "TIRE PRESS UNIT" },
        { k: "trtu",   label: "TIRE TEMP UNIT" },
        { k: "trcold", label: "TIRE TEMP COLD" },
        { k: "trhot",  label: "TIRE TEMP HOT" },
        { k: "htn",    label: "HIDE TACH NUMS" },
        { k: "hsl",    label: "HIDE SHIFT LIGHTS" },
        { k: "mbtn",   label: "MODE BUTTONS" },
        { k: "vshift", label: "V-SHIFT" },
        { k: "exit",   label: "EXIT" }
    ]
    // the PEAK: * picker rows appear only while SHOW PEAK GAUGE is on
    readonly property var peakItemKeys: ["pkrpm","pkspd","pkafr","pkotm","pkopr","pkcol","pkrst"]
    readonly property var items: itemsAll
    // a PEAK: * picker row is collapsed and skipped while SHOW PEAK GAUGE is off,
    // without changing the model identity (which would reset the selector to top)
    function rowHidden(k) { return !showPeakGauge && peakItemKeys.indexOf(k) !== -1; }
    // toggles + exit aren't hold-to-ramp; everything else is.
    readonly property var noRamp: ["speed", "dist", "cun", "otin", "otun", "opun", "asrc", "swap", "pkon", "pkpos", "pkrpm", "pkspd", "pkafr", "pkotm", "pkopr", "pkcol", "pkrst", "tron", "trpos", "trpu", "trtu", "htn", "hsl", "mbtn", "exit"]
    // the temp rows follow TEMP INPUT; done here, not in the model, because a new
    // model would reset the selector to the top
    function rowLabel(k, label) {
        if (k === "othi" || k === "otlo" || k === "otun") return tempName + " " + label;
        return k === "pkotm" ? label + tempName : label;
    }
    function isRampable(k) { return noRamp.indexOf(k) === -1; }
    function helpText(k) {
        switch (k) {
        case "shift": return "RPM where the redline / shift lights begin.";
        case "limit": return "Full-scale RPM at the top of the tach sweep.";
        case "rdamp": return "Needle smoothing (1 = sharp \u2192 10 = smooth).";
        case "red": case "green": case "blue": return "Accent colour (0-255) for the sweep and highlights.";
        case "speed": return "Units for speed, odometer and trip.";
        case "dist": return "ODO / TRIP units; AUTO follows the speed unit.";
        case "chi": return "Coolant warns above this temperature.";
        case "clo": return "Coolant shown cold below this temperature.";
        case "cun": return "Coolant temperature units.";
        case "fhi": return "Fuel sender reading for a full tank (shown as 100%). 100 = no scaling.";
        case "flo": return "Low-fuel warning below this.";
        case "fdmp": return "Smooths the fuel reading.";
        case "otin": return "What is wired to the oil-temp input: IAT or OIL TEMP. Each keeps its own HIGH / LOW.";
        case "othi": return (root.isOil ? "Oil temperature" : "Intake air temperature") + " warns above this.";
        case "otlo": return (root.isOil ? "Oil" : "Intake air") + " temperature bar starts here.";
        case "otun": return (root.isOil ? "Oil" : "Intake air") + " temperature units (or OFF).";
        case "ophi": return "Oil-pressure warning above this.";
        case "oplo": return "Low oil-pressure warning below this.";
        case "opun": return "Oil-pressure units (or OFF).";
        case "bhi": return "Battery warning above this voltage.";
        case "blo": return "Battery warning below this voltage.";
        case "boff": return "Added to the IC7's battery reading so it matches a meter at the battery (-2.0 to +2.0 V).";
        case "ahi": return "AFR warning above this (lean).";
        case "alo": return "AFR warning below this (rich).";
        case "asrc": return "AFR readout: AFR, Lambda, or OFF.";
        case "night": return "Night-time dimming level.";
        case "swap": return "Swap the RPM and SPEED centre readouts.";
        case "htn": return "Hide the small numbers around the tach.";
        case "hsl": return "Hide the shift-light strip.";
        case "mbtn": return "Show the RACE / SPORT mode buttons.";
        case "pkon": return "Show the PEAK (session-high) card.";
        case "pkpos": return "Which corner the PEAK card sits in.";
        case "pkrpm": case "pkspd": case "pkafr": case "pkotm": case "pkopr": case "pkcol":
            return "Include this reading on the PEAK card.";
        case "pkrst": return "Clear the stored session peaks.";
        case "vshift": return "Move the whole dash up / down for your seating height.";
        case "tron":   return "Tire pressure / temp card. AUTO shows it only when TPMS data is available (IC7 6.03+, receiver set in the IC7 TPMS settings).";
        case "trpos":  return "Which corner the TIRES card sits in (it replaces that gauge).";
        case "trpu":   return "Tire pressure units (PSI or BAR).";
        case "trtu":   return "Tire temperature units.";
        case "trcold": return "Tires show the accent colour (cold) below this, GREEN between cold and hot.";
        case "trhot":  return "Tires show ORANGE (hot) above this. Pressure alarms still flash RED.";
        case "exit": return "Save all settings and close the menu.";
        }
        return "";
    }

    function clamp(v, lo, hi) { return Math.max(lo, Math.min(hi, v)); }

    // dir = +1 (Up) / -1 (Down). Steps / clamps are chosen per setting.
    function applyValue(dir) {
        var k = items[sel].k;
        switch (k) {
        case "shift":  root.rpmredline   = clamp(root.rpmredline + dir * 100, 2000, root.rpmmax - 100); break;
        case "limit":  root.rpmmax       = clamp(root.rpmmax     + dir * 100, 4000, 12000);
                       if (root.rpmredline > root.rpmmax - 100) root.rpmredline = root.rpmmax - 100; break;
        case "rdamp":  root.rpmDamp      = clamp(root.rpmDamp    + dir,        1,    10);    break;
        case "red":    root.red          = clamp(root.red        + dir * 5,    0,    255);   break;
        case "green":  root.green        = clamp(root.green      + dir * 5,    0,    255);   break;
        case "blue":   root.blue         = clamp(root.blue       + dir * 5,    0,    255);   break;
        case "speed":  root.speedunits   = (root.speedunits === 0) ? 1 : 0;   break;
        case "dist":   root.distunits    = ((root.distunits + dir) % 3 + 3) % 3;   break;
        case "chi":    root.coolantHigh  = clamp(root.coolantHigh + dir * (root.tempunits === 1 ? 5/9 : 1), 60, 150);  break;
        case "clo":    root.coolantLow   = clamp(root.coolantLow  + dir * (root.tempunits === 1 ? 5/9 : 1), 0,  140);  break;
        case "cun":    root.tempunits    = ((root.tempunits + dir) % 3 + 3) % 3;    break;
        case "fhi":    root.fuelHigh     = clamp(root.fuelHigh + dir, 50, 100); break;
        case "flo":    root.fuelLow      = clamp(root.fuelLow  + dir, 0, 100); break;
        case "fdmp":   root.fuelDamp     = clamp(root.fuelDamp + dir, 0, 9);   break;
        case "otin":   root.toggleTempInput(); break;
        case "othi":   root.oilTempHigh  = clamp(root.oilTempHigh + dir * (root.oilTempUnits === 1 ? 5/9 : 1), 0, 250); break;
        case "otlo":   root.oilTempLow   = clamp(root.oilTempLow  + dir * (root.oilTempUnits === 1 ? 5/9 : 1), 0, 250); break;
        case "otun":   root.oilTempUnits = ((root.oilTempUnits + dir) % 3 + 3) % 3; break;
        case "pkon":   root.showPeakGauge = !root.showPeakGauge; break;
        case "pkpos":  root.peakGaugePosition = nextSlot(root.peakGaugePosition, dir, root.showTires ? root.tirePosition : 0); break;
        case "tron":   root.tireShow = ((root.tireShow + dir) % 3 + 3) % 3; break;
        case "trpos":  root.tirePosition = nextSlot(root.tirePosition, dir, root.showPeak ? root.peakGaugePosition : 0); break;
        case "trpu":   root.tirePressUnits = 1 - root.tirePressUnits; break;
        case "trtu":   root.tireTempUnits  = 1 - root.tireTempUnits;  break;
        case "trcold": root.tireTempCold = clamp(root.tireTempCold + dir, 0, Math.min(80, root.tireTempHot - 5)); break;
        case "trhot":  root.tireTempHot  = clamp(root.tireTempHot  + dir, root.tireTempCold + 5, 150); break;
        case "pkrpm":  root.peakShowRpm      = !root.peakShowRpm;      break;
        case "pkspd":  root.peakShowSpeed    = !root.peakShowSpeed;    break;
        case "pkafr":  root.peakShowAfr      = !root.peakShowAfr;      break;
        case "pkotm":  root.peakShowOilTemp  = !root.peakShowOilTemp;  break;
        case "pkopr":  root.peakShowOilPress = !root.peakShowOilPress; break;
        case "pkcol":  root.peakShowCoolant  = !root.peakShowCoolant;  break;
        case "pkrst":  if (dir > 0) root.resetPeaks(); break;
        case "ophi":   root.oilPressHigh = clamp(root.oilPressHigh + dir * (root.oilPressUnits === 1 ? 1.45038 : 1), 0, 200); break;
        case "oplo":   root.oilPressLow  = clamp(root.oilPressLow  + dir * (root.oilPressUnits === 1 ? 1.45038 : 1), 0, 200); break;
        case "opun":   root.oilPressUnits= ((root.oilPressUnits + dir) % 3 + 3) % 3; break;
        case "bhi":    root.batteryHigh  = clamp(root.batteryHigh + dir * 0.1, 0, 20); break;
        case "blo":    root.batteryLow   = clamp(root.batteryLow  + dir * 0.1, 0, 20); break;
        case "boff":   root.batteryOffset = Math.round(clamp(root.batteryOffset + dir * 0.1, -2, 2) * 10) / 10; break;
        case "ahi":    root.afrHigh      = clamp(root.afrHigh + dir * (root.afrSource === 0 ? 0.1/14.7 : 0.01), 0.5, 1.5); break;
        case "alo":    root.afrLow       = clamp(root.afrLow  + dir * (root.afrSource === 0 ? 0.1/14.7 : 0.01), 0.5, 1.5); break;
        case "asrc":   root.afrSource    = ((root.afrSource + dir) % 3 + 3) % 3; break;
        case "night":  root.nightlight   = clamp(root.nightlight + dir * 5, 0, 100); break;
        case "swap":   root.placementSwap = !root.placementSwap; break;
        case "htn":    root.hideTachNums  = !root.hideTachNums;  break;
        case "hsl":    root.hideShiftLights = !root.hideShiftLights; break;
        case "mbtn":   root.showModeButtons = !root.showModeButtons; break;
        case "vshift": root.vShift = clamp(root.vShift + dir * 2, -40, 40); break;
        case "exit":   if (dir > 0) { saveConfig(); closeMenu(); return; } break;
        }
        root.settingsRev += 1;          // triggers the ListView value cells to re-read
    }

    // value shown on the right of each row
    function valueText(k) {
        switch (k) {
        case "shift":  return String(root.rpmredline);
        case "limit":  return String(root.rpmmax);
        case "rdamp":  return String(root.rpmDamp);
        case "red":    return String(root.red);
        case "green":  return String(root.green);
        case "blue":   return String(root.blue);
        case "speed":  return root.speedunits === 0 ? "KM/H" : "MPH";
        case "dist":   return root.distunits === 0 ? "KM" : (root.distunits === 1 ? "MI" : "AUTO");
        case "chi":    return (root.tempunits === 1 ? Math.round(root.coolantHigh * 9/5 + 32) : Math.round(root.coolantHigh)) + "\u00B0";
        case "clo":    return (root.tempunits === 1 ? Math.round(root.coolantLow  * 9/5 + 32) : Math.round(root.coolantLow))  + "\u00B0";
        case "cun":    return root.tempunits === 0 ? "\u00B0C" : root.tempunits === 1 ? "\u00B0F" : "OFF";
        case "fhi":    return root.fuelHigh + "%";
        case "flo":    return root.fuelLow  + "%";
        case "fdmp":   return String(root.fuelDamp);
        case "otin":   return root.tempName;
        case "othi":   return (root.oilTempUnits === 1 ? Math.round(root.oilTempHigh * 9/5 + 32) : Math.round(root.oilTempHigh)) + "\u00B0";
        case "otlo":   return (root.oilTempUnits === 1 ? Math.round(root.oilTempLow  * 9/5 + 32) : Math.round(root.oilTempLow))  + "\u00B0";
        case "otun":   return root.oilTempUnits === 0 ? "\u00B0C" : root.oilTempUnits === 1 ? "\u00B0F" : "OFF";
        case "pkon":   return root.showPeakGauge ? "TRUE" : "FALSE";
        case "pkpos":  return root.peakGaugePosition === 1 ? "1 TL" : root.peakGaugePosition === 2 ? "2 TR" : root.peakGaugePosition === 3 ? "3 BL" : "4 BR";
        case "pkrpm":  return root.peakShowRpm      ? "TRUE" : "FALSE";
        case "pkspd":  return root.peakShowSpeed    ? "TRUE" : "FALSE";
        case "pkafr":  return root.peakShowAfr      ? "TRUE" : "FALSE";
        case "pkotm":  return root.peakShowOilTemp  ? "TRUE" : "FALSE";
        case "pkopr":  return root.peakShowOilPress ? "TRUE" : "FALSE";
        case "pkcol":  return root.peakShowCoolant  ? "TRUE" : "FALSE";
        case "pkrst":  return "PUSH \u25B2";
        case "ophi":   return root.oilPressUnits === 1 ? (root.oilPressHigh / 14.5038).toFixed(1) : String(Math.round(root.oilPressHigh));
        case "oplo":   return root.oilPressUnits === 1 ? (root.oilPressLow  / 14.5038).toFixed(1) : String(Math.round(root.oilPressLow));
        case "opun":   return root.oilPressUnits === 0 ? "PSI" : root.oilPressUnits === 1 ? "BAR" : "OFF";
        case "bhi":    return root.batteryHigh.toFixed(1) + "V";
        case "blo":    return root.batteryLow.toFixed(1) + "V";
        case "boff":   return (root.batteryOffset > 0 ? "+" : "") + root.batteryOffset.toFixed(1) + "V";
        case "ahi":    return root.afrSource === 0 ? (root.afrHigh * 14.7).toFixed(1) : root.afrHigh.toFixed(2) + "\u03BB";
        case "alo":    return root.afrSource === 0 ? (root.afrLow  * 14.7).toFixed(1) : root.afrLow.toFixed(2)  + "\u03BB";
        case "asrc":   return root.afrSource === 0 ? "AFR" : root.afrSource === 1 ? "LAMBDA" : "OFF";
        case "night":  return root.nightlight === 0 ? "OFF" : String(root.nightlight);
        case "swap":   return root.placementSwap ? "TRUE" : "FALSE";
        case "htn":    return root.hideTachNums  ? "TRUE" : "FALSE";
        case "hsl":    return root.hideShiftLights ? "TRUE" : "FALSE";
        case "mbtn":   return root.showModeButtons ? "TRUE" : "FALSE";
        case "vshift": return (root.vShift > 0 ? "+" : "") + root.vShift + " px";
        case "tron":   return root.tireShow === 0 ? "OFF" : (root.tireShow === 1 ? "ON" : "AUTO");
        case "trpos":  return root.tirePosition === 1 ? "1 TL" : root.tirePosition === 2 ? "2 TR" : root.tirePosition === 3 ? "3 BL" : "4 BR";
        case "trpu":   return root.tirePressUnits === 1 ? "BAR" : "PSI";
        case "trtu":   return root.tireTempUnits === 1 ? "\u00B0F" : "\u00B0C";
        case "trcold": return root.fmtTireTemp(root.tireTempCold);
        case "trhot":  return root.fmtTireTemp(root.tireTempHot);
        case "exit":   return "SAVE";
        }
        return "";
    }

    function openMenu()  { menuOpen = true; sel = 0; upArmed = false; downArmed = false; upHold = 0; downHold = 0; try { if (root.d) root.d.settings_on_offdata = 1; } catch (e) {} }
    function closeMenu() { menuOpen = false; try { if (root.d) root.d.settings_on_offdata = 0; } catch (e) {} }
    function moveSel(dir){
        var n = items.length;
        do { sel = ((sel + dir) % n + n) % n; } while (rowHidden(items[sel].k));
    }

    // ---- input handling (signal-driven edge detection) ---------------------
    function evalEdges() {
        var u = dUp(), dn = dDown(), l = dLeft(), r = dRight();
        if (!menuOpen) {
            if (u && !pUp) openMenu();
        } else {
            if (l && !pLeft)  moveSel(-1);
            if (r && !pRight) moveSel(1);
            if (u && !pUp)   { applyValue(1);  upHold = 0; }
            if (dn && !pDown){ applyValue(-1); downHold = 0; }
        }
        pUp = u; pDown = dn; pLeft = l; pRight = r;
        // mirror the flasher/bulb state (poll-driven; works without change signals)
        root.tLeftActive  = ((root.inputs & 0x40) !== 0);
        root.tRightActive = ((root.inputs & 0x80) !== 0);
    }
    Connections {
        target: root.d
        ignoreUnknownSignals: true
        function onInputsdataChanged()     { root.evalEdges(); }
        function onUdp_packetdataChanged() { root.evalEdges(); }
    }
    // Some backends update inputsdata without emitting a change signal, so the
    // Connections above may never fire on the hardware. Poll as a fallback —
    // evalEdges() is edge-triggered (via pUp/pDown/...), so this is harmless.
    Timer {
        interval: 30; running: true; repeat: true
        onTriggered: root.evalEdges()
    }
    Timer {   // hold-to-ramp for numeric rows (only runs while the menu is open)
        interval: 90; running: root.menuOpen; repeat: true
        onTriggered: {
            if (root.menuOpen && root.isRampable(root.items[root.sel].k)) {
                // upArmed/downArmed gate the ramp until the button is released
                // once, so the same Up-press that opened the menu can't ramp.
                if (root.dUp()) {
                    if (root.upArmed) { root.upHold += 1;
                        var ru = Math.max(1, 3 - Math.floor((root.upHold - 2) / 5));
                        if (root.upHold > 2 && root.upHold % ru === 0) root.applyValue(1);
                    }
                } else { root.upArmed = true; root.upHold = 0; }
                if (root.dDown()) {
                    if (root.downArmed) { root.downHold += 1;
                        var rd = Math.max(1, 3 - Math.floor((root.downHold - 2) / 5));
                        if (root.downHold > 2 && root.downHold % rd === 0) root.applyValue(-1);
                    }
                } else { root.downArmed = true; root.downHold = 0; }
            }
            // menu repaints only on navigation (openMenu/moveSel/applyValue),
            // so there is no per-pulse repaint here — keeps the IC7 responsive.
        }
    }

    // ---- settings overlay: panel + ListView -------------------------------
    //  Item-based, not a Canvas: only the rows that change repaint, the view
    //  recycles off-screen rows, and Rectangle.radius gives reliable rounded
    //  corners (no arcTo). Driven entirely by the D-pad: currentIndex follows
    //  root.sel; value cells re-read valueText() when settingsRev bumps.
    Item {
        id: menu
        anchors.fill: parent
        visible: root.menuOpen

        readonly property int visibleRows: 11
        readonly property int rowH: 30

        Rectangle { anchors.fill: parent; color: "#03050c"; opacity: 0.80 }   // dim the full-size dash behind

        Rectangle {
            id: panel
            width: 772; height: 452; anchors.centerIn: parent
            radius: 16; color: "#0a0f1a"; border.color: "#1e2a44"; border.width: 2

            Text {
                text: "SETTINGS"; color: "#ffffff"
                font.pixelSize: 24; font.bold: true; font.family: root.menuFont
                anchors.horizontalCenter: parent.horizontalCenter; y: 12
            }
            Rectangle { x: 24; y: 46; width: parent.width - 48; height: 3; color: root.accent }

            // ----- LEFT: settings list -----
            ListView {
                id: menuList
                x: 22; y: 60
                width: 356; height: menu.visibleRows * menu.rowH
                clip: true
                interactive: false
                model: root.items
                currentIndex: root.sel
                highlightMoveDuration: 0
                highlightRangeMode: ListView.ApplyRange
                preferredHighlightBegin: 5 * menu.rowH
                preferredHighlightEnd:   6 * menu.rowH
                delegate: Item {
                    id: row
                    width: ListView.view.width
                    height: root.rowHidden(modelData.k) ? 0 : menu.rowH
                    visible: !root.rowHidden(modelData.k)
                    property bool current: ListView.isCurrentItem
                    Rectangle { visible: row.current; x: 0; y: 3; width: parent.width - 30; height: menu.rowH - 6; radius: 7; color: root.accent; opacity: 0.26 }
                    Rectangle { visible: row.current; x: 0; y: 3; width: 4; height: menu.rowH - 6; color: root.accent }
                    Text {
                        text: root.rowLabel(modelData.k, modelData.label)
                        x: 20; anchors.verticalCenter: parent.verticalCenter
                        color: row.current ? "#ffffff" : "#9fb2d0"
                        font.pixelSize: 17; font.bold: true; font.family: root.menuFont
                    }
                    Text {
                        anchors.right: parent.right; anchors.rightMargin: 30
                        anchors.verticalCenter: parent.verticalCenter
                        text: { var r = root.settingsRev; return root.valueText(modelData.k); }
                        color: row.current ? "#ffffff" : root.accent
                        font.pixelSize: 17; font.bold: true; font.family: root.menuFont
                    }
                }
            }
            Rectangle {   // scrollbar
                visible: menuList.contentHeight > menuList.height
                x: 384; y: 60; width: 4; height: menu.visibleRows * menu.rowH
                radius: 2; color: "#1c2740"
                Rectangle { x: 0; width: 4; radius: 2; color: root.accent
                    y: parent.height * menuList.visibleArea.yPosition
                    height: Math.max(24, parent.height * menuList.visibleArea.heightRatio) }
            }

            // ----- RIGHT: live preview of the running dash + per-row help -----
            Text { x: 404; y: 44; text: "LIVE PREVIEW"; color: "#7f93b6"
                   font.pixelSize: 13; font.bold: true; font.family: root.menuFont }
            Rectangle {
                x: 404; y: 62; width: 344; height: 206
                color: "#05080f"; border.color: "#1e2a44"; border.width: 1; radius: 6; clip: true
                ShaderEffectSource {
                    anchors.fill: parent; anchors.margins: 1
                    sourceItem: dashView
                    live: root.menuOpen
                    hideSource: false
                }
            }
            Text {   // per-row help
                x: 404; y: 282; width: 344; wrapMode: Text.WordWrap
                text: root.helpText(root.items[root.sel].k)
                color: "#cfe0f5"; font.pixelSize: 15; font.family: root.menuFont
            }

            Text {
                text: "Default units:  km \u00B7 \u00B0C \u00B7 bar \u00B7 \u03BB"
                color: "#7f93b6"; font.pixelSize: 12; font.family: root.menuFont
                x: 24; y: parent.height - 46
            }
            Text {
                text: "L / R  SELECT      U / D  CHANGE      EXIT + U  SAVE"
                color: "#5f6f8a"; font.pixelSize: 13; font.family: root.menuFont
                anchors.horizontalCenter: parent.horizontalCenter
                y: parent.height - 26
            }
        }
    }

    // ---- rev-lag debug readout (OFF by default). Flip showRawRpm to true to
    //      compare the raw rpm (from rpmtest) against the smoothed value on the
    //      needle while tuning a dash: if "raw" tracks the rev but "disp" trails,
    //      the lag is the spring (tune RPM DAMPING); if "raw" itself trails, the
    //      lag is upstream in the rpmdata feed. Sits below the cowl line (y:54).
    Rectangle {
        visible: root.showRawRpm
        x: 4; y: 54; width: dbgText.implicitWidth + 8; height: dbgText.implicitHeight + 4
        color: "#000000"; opacity: 0.55; radius: 4
    }
    Text {
        id: dbgText
        visible: root.showRawRpm
        x: 8; y: 56
        color: "#ffd23a"
        font.pixelSize: 14; font.bold: true
        font.family: uiFontR.status === FontLoader.Ready ? uiFontR.name : "sans-serif"
        text: "raw " + Math.round(root.rpm)
              + "   disp " + Math.round(root.rpmDisplay)
              + "   \u0394 " + Math.round(root.rpm - root.rpmDisplay)
    }

    // ---- raw-sensor readout (OFF by default). Flip showRawSensors to true to
    //      see the RAW values the host sends, to check unit/scale assumptions
    //      (e.g. is oilpressuredata really PSI?). Stacks under the rev-lag line.
    Rectangle {
        visible: root.showRawSensors
        x: 4; y: 76; width: rawSensText.implicitWidth + 8; height: rawSensText.implicitHeight + 4
        color: "#000000"; opacity: 0.55; radius: 4
    }
    Text {
        id: rawSensText
        visible: root.showRawSensors
        x: 8; y: 78
        color: "#7ee787"
        font.pixelSize: 13; font.bold: true
        font.family: uiFontR.status === FontLoader.Ready ? uiFontR.name : "sans-serif"
        text: "oilP=" + (root.d ? root.d.oilpressuredata : "?")
              + "  oilT=" + (root.d ? root.d.oiltempdata : "?")
              + "  cool=" + (root.d ? root.d.watertempdata : "?")
              + "  o2=" + (root.d ? root.d.o2data : "?")
              + "  spd=" + (root.d ? root.d.speeddata : "?")
    }
}
