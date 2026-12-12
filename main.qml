// Range Flash & Beep — QField app plugin
//
// Whenever a Range (number) field is changed with its + / - buttons
// (or by typing), in any layer's feature form, including child forms
// opened from relation editors:
//   up   -> field (or whole form) flashes green (or blue), high beep, one vibration
//   down -> field (or whole form) flashes red (or orange) (twice if set), low beep,
//           two shorter vibrations
// Also (each can be switched off):
//   checkbox fields: switched on = up, switched off = down
//   slider fields: one cue when the slider is let go (higher = up, lower = down)
//   + pressed at the field's maximum, or - at its minimum (nothing changes):
//           grey flash, two-pulse buzz, one long vibration
//
// Settings (cog button next to the plugin in QField's plugin manager):
// on/off per effect; with "Show advanced settings": flash colours (incl.
// colour-blind friendly), flash area, double flash, flash length, beep volume,
// sound player, vibration lengths and gap, checkbox, slider and limit feedback.
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtCore

Item {
  id: plugin

  // ---- fixed tuning -------------------------------------------------------
  // Colour schemes: "greenred" (default) or "blueorange" (colour-blind friendly,
  // Okabe-Ito blue/orange: easy to tell apart with any type of colour blindness)
  readonly property var schemes: ({
    greenred: { up: "#00c800", down: "#dc0000" },
    blueorange: { up: "#0072b2", down: "#e69f00" }
  })
  readonly property var scheme: schemes[settings.colorScheme] || schemes.greenred
  readonly property color upColor: scheme.up
  readonly property color downColor: scheme.down
  property real flashStrength: 0.45     // 0..1
  readonly property int flashMsMin: 150   // brief flash ...
  readonly property int flashMsMax: 3000  // ... to a slow fade
  // single flash fade time (from settings); the double flash takes a bit longer
  // in all (never under 300 ms, so the two flashes can still be seen)
  readonly property int flashMs: Math.max(flashMsMin, Math.min(flashMsMax, settings.flashMs))
  readonly property int doubleFlashMs: Math.max(300, Math.round(flashMs * 1.1))
  readonly property int vibrateMin: 10
  readonly property int vibrateMax: 200
  readonly property color limitColor: "#808080"   // + at the maximum / - at the minimum
  // -------------------------------------------------------------------------

  // Remembered between sessions; changed from the settings dialog
  Settings {
    id: settings
    category: "RangeFlashBeep"
    property bool flashEnabled: true
    property bool beepEnabled: true
    property bool vibrateEnabled: true
    property bool showAdvanced: false     // settings dialog: show the detailed options
    property string flashArea: "field"    // "field" = field background, "form" = entire form
    property string colorScheme: "greenred" // or "blueorange"
    // flash twice when the value goes down (new name so the single-flash
    // default also applies where the old doubleFlashDown=true was saved)
    property bool downFlashTwice: false
    property int flashMs: 450             // how long the flash takes to fade
    property real beepVolume: 0.7         // 0..1
    property bool alternativePlayer: true // MediaPlayer instead of SoundEffect
    property int vibrateMs: 50            // the single "up" pulse
    property int doublePercent: 50        // each "down" pulse, as % of the single pulse
    property int vibrateGapMs: 80         // pause between the two "down" pulses
    property bool checkboxEnabled: true   // checkbox fields: on = up, off = down
    property bool sliderEnabled: true     // slider fields: one cue when let go
    property bool limitEnabled: true      // warn when + / - is pressed at the limit
  }

  // Settings dialog: an effect's detailed options show only with "Show advanced
  // settings" ticked and that effect switched on (hidden options still apply)
  readonly property bool showFlashOptions: settings.showAdvanced && settings.flashEnabled
  readonly property bool showBeepOptions: settings.showAdvanced && settings.beepEnabled
  readonly property bool showVibrateOptions: settings.showAdvanced && settings.vibrateEnabled

  property var mainWindow: iface.mainWindow()
  property var overlayDrawer: iface.findItemByObjectName('overlayFeatureFormDrawer')
  property var featureListForm: iface.findItemByObjectName('featureForm')
  property var addForm: overlayDrawer ? overlayDrawer.featureForm : null
  property var editForm: null
  // One Connections object per feature form we listen to: the add form, the
  // edit form, and child forms (opened from relation editors), which QField
  // creates on demand as popups
  property var hooks: []
  // Overlay children (popups) already searched for forms
  property var overlaySeen: []
  // Two players per tone so a quick second tap doesn't cut the first beep off
  property var upSounds: []
  property var downSounds: []
  property var limitSounds: []
  // One Connections object per Range editor, to catch + / - pressed at the limit
  property var editorHooks: []
  // The field the form has just changed (lets a press at the limit be told
  // apart from a real change); cleared once the current event is handled
  property var justChanged: null
  // The slider being dragged: { form, loaders, slider, start } until it is let go
  property var sliderGesture: null

  readonly property bool canVibrate: typeof platformUtilities !== 'undefined'
                                     && !!platformUtilities && typeof platformUtilities.vibrate === 'function'

  function clampMs(v) {
    return Math.max(vibrateMin, Math.min(vibrateMax, Math.round(v)));
  }

  function clampPercent(v) {
    return Math.max(10, Math.min(100, Math.round(v)));
  }

  function singleMs() {
    return clampMs(settings.vibrateMs);
  }

  // Each of the two "down" pulses; never shorter than vibrateMin
  function doubleMs() {
    return clampMs(singleMs() * clampPercent(settings.doublePercent) / 100);
  }

  Component.onCompleted: {
    hookForm(addForm);
    findEditForm();
    scanOverlay();
    buildSounds();
    log("loaded on " + Qt.platform.os
        + " | add form " + (addForm ? "found" : "NOT found")
        + " | edit form " + (editForm ? "found" : "NOT found")
        + " | child forms " + (overlayProbe.overlayItem ? "watched" : "NOT watched")
        + " | sound player " + playerName()
        + " | vibrate " + (canVibrate ? "available" : "NOT available"));
  }

  onAddFormChanged: hookForm(addForm)
  onEditFormChanged: hookForm(editForm)

  Component {
    id: formHook
    Connections {
      id: hookConnection
      ignoreUnknownSignals: true
      function onValueChanged(field, oldValue, newValue) {
        plugin.handleChange(hookConnection.target, field, oldValue, newValue);
      }
    }
  }

  Component {
    id: editorHook
    Connections {
      id: editorConnection
      ignoreUnknownSignals: true
      property var loader: null
      property var form: null
      property var buttons: []
      property real lastHeldAt: 0
      function onValueChangeRequested(value, isNull) {
        plugin.handleRequest(editorConnection, value, isNull);
      }
    }
  }

  // Look for new Range editors while a form is open (QField builds a tab's
  // fields when it is first shown)
  Timer {
    interval: 1000
    repeat: true
    running: settings.limitEnabled
    onTriggered: plugin.scanEditors()
  }

  // The edit form is built inside the feature list panel
  Connections {
    target: plugin.featureListForm
    ignoreUnknownSignals: true
    function onVisibleChanged() {
      plugin.findEditForm();
    }
  }

  // Popups (including child feature forms) are shown in the window's overlay
  Item {
    id: overlayProbe
    parent: plugin.mainWindow ? plugin.mainWindow.contentItem : null
    visible: false
    readonly property var overlayItem: Overlay.overlay
  }

  Connections {
    target: overlayProbe.overlayItem
    ignoreUnknownSignals: true
    function onChildrenChanged() {
      plugin.scanOverlay();
    }
  }

  Connections {
    target: settings
    function onAlternativePlayerChanged() {
      plugin.buildSounds();
    }
  }

  // Slider fields: wait until the slider is let go, then one cue for the whole drag
  Connections {
    target: plugin.sliderGesture ? plugin.sliderGesture.slider : null
    ignoreUnknownSignals: true
    function onPressedChanged() {
      if (plugin.sliderGesture && !plugin.sliderGesture.slider.pressed)
        sliderSettle.restart();
    }
  }

  // a moment after letting go, in case the last value arrives just after
  Timer {
    id: sliderSettle
    interval: 60
    onTriggered: plugin.finishSlider()
  }

  Timer {
    id: secondPulse
    interval: plugin.doubleMs() + plugin.clampMs(settings.vibrateGapMs)
    onTriggered: plugin.vibrate(plugin.doubleMs())
  }

  // Test buttons fire just after the finger is lifted
  Timer {
    id: testDelay
    interval: 150
    property bool up: true
    onTriggered: plugin.runTest(up)
  }

  // ---- settings dialog (QField plugin manager cog button) ------------------

  function configure() {
    settingsDialog.open();
  }

  Dialog {
    id: settingsDialog
    parent: plugin.mainWindow ? plugin.mainWindow.contentItem : plugin
    visible: false
    modal: true
    width: Math.min(400, (plugin.mainWindow ? plugin.mainWindow.width : 440) - 24)
    height: Math.min(implicitHeight, (plugin.mainWindow ? plugin.mainWindow.height : implicitHeight + 24) - 24)
    x: ((plugin.mainWindow ? plugin.mainWindow.width : width) - width) / 2
    y: Math.max(12, ((plugin.mainWindow ? plugin.mainWindow.height : height) - height) * 0.3)
    title: qsTr("Range Flash & Beep")
    // Close button always shown below the scrolling options (with advanced
    // settings the dialog can fill the screen, leaving nowhere to tap outside)
    standardButtons: Dialog.Close
    closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside

    // Height comes only from the content (width is fixed by the dialog), so
    // the dialog can't get into a resize loop; scrolls on short screens.
    Flickable {
      id: scroll
      anchors.fill: parent
      implicitHeight: content.implicitHeight
      contentWidth: width
      contentHeight: content.implicitHeight
      clip: true
      boundsBehavior: Flickable.StopAtBounds
      ScrollBar.vertical: ScrollBar {}

      ColumnLayout {
        id: content
        width: scroll.width
        spacing: 2

        Label {
          Layout.fillWidth: true
          wrapMode: Text.WordWrap
          opacity: 0.7
          text: qsTr("Feedback when a number field is changed with its + / - buttons.")
        }

        Switch {
          objectName: "rfbFlashSwitch"
          Layout.fillWidth: true
          text: qsTr("Flash")
          checked: settings.flashEnabled
          onToggled: settings.flashEnabled = checked
        }

        ButtonGroup { id: colorGroup }

        // Colours, each with a swatch (up colour, down colour)
        Flow {
          Layout.fillWidth: true
          Layout.leftMargin: 12
          visible: plugin.showFlashOptions
          Repeater {
            model: [
              { key: "greenred", label: qsTr("Green / red") },
              { key: "blueorange", label: qsTr("Blue / orange (colour-blind friendly)") }
            ]
            Row {
              spacing: 2
              RadioButton {
                objectName: modelData.key === "greenred" ? "rfbColorGreenRed" : "rfbColorBlueOrange"
                ButtonGroup.group: colorGroup
                text: modelData.label
                checked: (settings.colorScheme === "blueorange") === (modelData.key === "blueorange")
                onToggled: if (checked) settings.colorScheme = modelData.key
              }
              Rectangle {
                anchors.verticalCenter: parent.verticalCenter
                width: 14; height: 14; radius: 3
                color: plugin.schemes[modelData.key].up
                opacity: parent.enabled ? 1 : 0.4
              }
              Rectangle {
                anchors.verticalCenter: parent.verticalCenter
                width: 14; height: 14; radius: 3
                color: plugin.schemes[modelData.key].down
                opacity: parent.enabled ? 1 : 0.4
              }
              Item { width: 10; height: 1 }
            }
          }
        }

        // RadioButtons sharing a parent are mutually exclusive;
        // Flow puts the second one below the first on narrow screens
        Flow {
          Layout.fillWidth: true
          Layout.leftMargin: 12
          visible: plugin.showFlashOptions
          RadioButton {
            objectName: "rfbFlashField"
            text: qsTr("Field background")
            checked: settings.flashArea !== "form"
            onToggled: if (checked) settings.flashArea = "field"
          }
          RadioButton {
            objectName: "rfbFlashForm"
            text: qsTr("Entire form")
            checked: settings.flashArea === "form"
            onToggled: if (checked) settings.flashArea = "form"
          }
        }

        CheckBox {
          objectName: "rfbDoubleFlash"
          Layout.fillWidth: true
          Layout.leftMargin: 12
          visible: plugin.showFlashOptions
          text: qsTr("Double flash when going down (tells up from down without colour)")
          checked: settings.downFlashTwice
          onToggled: settings.downFlashTwice = checked
          contentItem: Label {
            leftPadding: parent.indicator.width + parent.spacing
            text: parent.text
            wrapMode: Text.WordWrap
            verticalAlignment: Text.AlignVCenter
            opacity: parent.enabled ? 1 : 0.4
          }
        }

        // brief flash (left) to slow fade (right)
        RowLayout {
          Layout.fillWidth: true
          Layout.leftMargin: 12
          visible: plugin.showFlashOptions
          Label {
            text: qsTr("Length %1 s").arg((plugin.flashMs / 1000).toFixed(2))
            Layout.preferredWidth: 130
            wrapMode: Text.WordWrap
          }
          Slider {
            objectName: "rfbFlashLength"
            Layout.fillWidth: true
            from: plugin.flashMsMin
            to: plugin.flashMsMax
            stepSize: 50
            snapMode: Slider.SnapAlways
            value: plugin.flashMs
            onMoved: settings.flashMs = Math.round(value / 50) * 50
          }
        }

        // ---- beep
        Switch {
          objectName: "rfbBeepSwitch"
          Layout.fillWidth: true
          text: qsTr("Beep (high up, low down)")
          checked: settings.beepEnabled
          onToggled: settings.beepEnabled = checked
        }

        RowLayout {
          Layout.fillWidth: true
          Layout.leftMargin: 12
          visible: plugin.showBeepOptions
          Label {
            text: qsTr("Volume %1%").arg(Math.round(volumeSlider.value * 100))
            Layout.preferredWidth: 130
            wrapMode: Text.WordWrap
          }
          Slider {
            id: volumeSlider
            objectName: "rfbVolumeSlider"
            Layout.fillWidth: true
            from: 0.1
            to: 1.0
            stepSize: 0.05
            value: settings.beepVolume
            onMoved: settings.beepVolume = value
          }
        }

        CheckBox {
          objectName: "rfbPlayerCheck"
          Layout.fillWidth: true
          Layout.leftMargin: 12
          visible: plugin.showBeepOptions
          text: qsTr("Alternative sound player (try switching if beeps crackle)")
          checked: settings.alternativePlayer
          onToggled: settings.alternativePlayer = checked
          contentItem: Label {
            leftPadding: parent.indicator.width + parent.spacing
            text: parent.text
            wrapMode: Text.WordWrap
            verticalAlignment: Text.AlignVCenter
          }
        }

        // ---- vibrate
        Switch {
          objectName: "rfbVibrateSwitch"
          Layout.fillWidth: true
          text: Qt.platform.os === "android" ? qsTr("Vibrate (once up, twice down)") : qsTr("Vibrate (once up, twice down) – Android only")
          checked: settings.vibrateEnabled
          onToggled: settings.vibrateEnabled = checked
        }

        RowLayout {
          Layout.fillWidth: true
          Layout.leftMargin: 12
          visible: plugin.showVibrateOptions
          Label {
            text: qsTr("Single %1 ms").arg(plugin.singleMs())
            Layout.preferredWidth: 130
            wrapMode: Text.WordWrap
          }
          Slider {
            id: vibrateSlider
            objectName: "rfbVibrateSlider"
            Layout.fillWidth: true
            from: plugin.vibrateMin
            to: plugin.vibrateMax
            stepSize: 5
            value: plugin.singleMs()
            onMoved: settings.vibrateMs = value
          }
        }

        RowLayout {
          Layout.fillWidth: true
          Layout.leftMargin: 12
          visible: plugin.showVibrateOptions
          Label {
            text: qsTr("Double %1% (%2 ms)").arg(plugin.clampPercent(settings.doublePercent)).arg(plugin.doubleMs())
            Layout.preferredWidth: 130
            wrapMode: Text.WordWrap
          }
          Slider {
            id: doubleSlider
            objectName: "rfbDoubleSlider"
            Layout.fillWidth: true
            from: 10
            to: 100
            stepSize: 5
            value: plugin.clampPercent(settings.doublePercent)
            onMoved: settings.doublePercent = value
          }
        }

        RowLayout {
          Layout.fillWidth: true
          Layout.leftMargin: 12
          visible: plugin.showVibrateOptions
          Label {
            text: qsTr("Gap %1 ms").arg(gapSlider.value)
            Layout.preferredWidth: 130
            wrapMode: Text.WordWrap
          }
          Slider {
            id: gapSlider
            objectName: "rfbGapSlider"
            Layout.fillWidth: true
            from: plugin.vibrateMin
            to: plugin.vibrateMax
            stepSize: 5
            value: plugin.clampMs(settings.vibrateGapMs)
            onMoved: settings.vibrateGapMs = value
          }
        }

        // ---- other kinds of feedback
        Label {
          Layout.fillWidth: true
          Layout.topMargin: 6
          visible: settings.showAdvanced
          wrapMode: Text.WordWrap
          font.bold: true
          text: qsTr("Also use with")
        }

        CheckBox {
          objectName: "rfbCheckboxes"
          Layout.fillWidth: true
          Layout.leftMargin: 12
          visible: settings.showAdvanced
          text: qsTr("Checkbox fields (switched on = up, off = down)")
          checked: settings.checkboxEnabled
          onToggled: settings.checkboxEnabled = checked
          contentItem: Label {
            leftPadding: parent.indicator.width + parent.spacing
            text: parent.text
            wrapMode: Text.WordWrap
            verticalAlignment: Text.AlignVCenter
          }
        }

        CheckBox {
          objectName: "rfbSliders"
          Layout.fillWidth: true
          Layout.leftMargin: 12
          visible: settings.showAdvanced
          text: qsTr("Slider fields (one cue when let go: higher = up, lower = down)")
          checked: settings.sliderEnabled
          onToggled: settings.sliderEnabled = checked
          contentItem: Label {
            leftPadding: parent.indicator.width + parent.spacing
            text: parent.text
            wrapMode: Text.WordWrap
            verticalAlignment: Text.AlignVCenter
          }
        }

        CheckBox {
          objectName: "rfbLimit"
          Layout.fillWidth: true
          Layout.leftMargin: 12
          visible: settings.showAdvanced
          text: qsTr("+ pressed at the maximum or − at the minimum (grey flash, buzz, long vibration)")
          checked: settings.limitEnabled
          onToggled: settings.limitEnabled = checked
          contentItem: Label {
            leftPadding: parent.indicator.width + parent.spacing
            text: parent.text
            wrapMode: Text.WordWrap
            verticalAlignment: Text.AlignVCenter
          }
        }

        CheckBox {
          objectName: "rfbAdvanced"
          Layout.fillWidth: true
          Layout.topMargin: 6
          text: qsTr("Show advanced settings")
          checked: settings.showAdvanced
          onToggled: settings.showAdvanced = checked
        }

        // ---- test
        RowLayout {
          Layout.fillWidth: true
          Layout.topMargin: 6
          Button {
            id: testDownButton
            objectName: "rfbTestDown"
            Layout.fillWidth: true
            text: qsTr("Test −")
            onClicked: plugin.test(false)
          }
          Button {
            id: testUpButton
            objectName: "rfbTestUp"
            Layout.fillWidth: true
            text: qsTr("Test +")
            onClicked: plugin.test(true)
          }
        }
      }
    }
  }

  function test(up) {
    testDelay.up = up;
    testDelay.restart();
  }

  function runTest(up) {
    // "Entire form" flashes the dialog; "Field background" the pressed button
    if (settings.flashEnabled)
      flash(settings.flashArea === "form" ? scroll : (up ? testUpButton : testDownButton), up);
    feedback(up);
    log("test " + (up ? "+" : "−")
        + " | beep " + (!settings.beepEnabled ? "off" : (soundsReady() ? "played at " + Math.round(settings.beepVolume * 100) + "% with " + playerName() : "NOT ready (" + playerName() + ")"))
        + " | vibrate " + (!settings.vibrateEnabled ? "off" : (canVibrate ? (up ? "1 x " + singleMs() + " ms" : "2 x " + doubleMs() + " ms, gap " + clampMs(settings.vibrateGapMs) + " ms") + " requested" : "NOT available")));
  }

  // ---- feedback -------------------------------------------------------------

  function log(message) {
    try {
      iface.logMessage("Range Flash & Beep: " + message);
    } catch (e) {
      console.log("Range Flash & Beep: " + message);
    }
  }

  Component {
    id: flashComponent

    Rectangle {
      id: flashRect
      objectName: "rangeFlashBeepOverlay"
      anchors.fill: parent
      z: 100000
      opacity: 0
      visible: opacity > 0
      color: "transparent"
      radius: parent && parent.background && parent.background.radius !== undefined ? parent.background.radius : 0

      function flash(c, twice) {
        fade.stop();
        doubleFade.stop();
        color = c;
        if (twice)
          doubleFade.start();
        else
          fade.start();
      }

      NumberAnimation {
        id: fade
        target: flashRect
        property: "opacity"
        from: plugin.flashStrength
        to: 0
        duration: plugin.flashMs
        easing.type: Easing.OutQuad
      }

      // two flashes: 36% fade, 12% pause, 52% fade of doubleFlashMs
      SequentialAnimation {
        id: doubleFade
        NumberAnimation { target: flashRect; property: "opacity"; from: plugin.flashStrength; to: 0; duration: Math.round(plugin.doubleFlashMs * 0.36); easing.type: Easing.OutQuad }
        PauseAnimation { duration: Math.round(plugin.doubleFlashMs * 0.12) }
        NumberAnimation { target: flashRect; property: "opacity"; from: plugin.flashStrength; to: 0; duration: Math.round(plugin.doubleFlashMs * 0.52); easing.type: Easing.OutQuad }
      }
    }
  }

  function playerName() {
    return settings.alternativePlayer ? "MediaPlayer" : "SoundEffect";
  }

  // Wraps SoundEffect or MediaPlayer behind the same small interface
  function makePlayer(fileName) {
    const url = Qt.resolvedUrl(fileName);
    try {
      if (settings.alternativePlayer) {
        const p = Qt.createQmlObject('import QtMultimedia; MediaPlayer { audioOutput: AudioOutput {} }', plugin);
        p.source = url;
        return {
          obj: p,
          busy: function() { return p.playbackState === 1; },             // PlayingState
          ready: function() { return p.error === 0 && p.mediaStatus !== 0 && p.mediaStatus !== 7; },
          play: function(volume) { p.audioOutput.volume = volume; p.position = 0; p.play(); }
        };
      }
      const s = Qt.createQmlObject('import QtMultimedia; SoundEffect {}', plugin);
      s.source = url;
      return {
        obj: s,
        busy: function() { return s.playing; },
        ready: function() { return s.status === 2; },                       // Ready
        play: function(volume) { s.volume = volume; s.play(); }
      };
    } catch (e) {
      log("sound player " + playerName() + " unavailable: " + e);
      return null;
    }
  }

  function buildSounds() {
    const old = upSounds.concat(downSounds, limitSounds);
    for (let i = 0; i < old.length; i++)
      old[i].obj.destroy();
    upSounds = [makePlayer("beep_up.wav"), makePlayer("beep_up.wav")].filter(s => s !== null);
    downSounds = [makePlayer("beep_down.wav"), makePlayer("beep_down.wav")].filter(s => s !== null);
    limitSounds = [makePlayer("beep_limit.wav")].filter(s => s !== null);
  }

  function soundsReady() {
    return upSounds.length > 0 && downSounds.length > 0 && upSounds[0].ready() && downSounds[0].ready();
  }

  function beep(up) {
    playFrom(up ? upSounds : downSounds);
  }

  function playFrom(pool) {
    if (!settings.beepEnabled)
      return;
    for (let i = 0; i < pool.length; i++) {
      if (!pool[i].busy()) {
        pool[i].play(settings.beepVolume);
        return;
      }
    }
    // all players busy (very fast taps): skip rather than cut a beep off
  }

  function vibrate(ms) {
    if (settings.vibrateEnabled && canVibrate)
      platformUtilities.vibrate(ms);
  }

  function feedback(up) {
    beep(up);
    vibrate(up ? singleMs() : doubleMs());
    if (up || !settings.vibrateEnabled)
      secondPulse.stop();
    else
      secondPulse.restart();
  }

  // + pressed at the maximum / - at the minimum: grey flash, buzz, one long vibration
  function limitFeedback(target) {
    if (settings.flashEnabled && target)
      flashWith(target, limitColor, false);
    playFrom(limitSounds);
    secondPulse.stop();
    vibrate(Math.min(400, singleMs() * 3));
  }

  // up: one flash in the up colour; down: down colour, twice if enabled
  function flash(target, up) {
    flashWith(target, up ? upColor : downColor, !up && settings.downFlashTwice);
  }

  function flashWith(target, color, twice) {
    let overlay = null;
    for (let i = 0; i < target.children.length; i++) {
      if (target.children[i].objectName === "rangeFlashBeepOverlay") {
        overlay = target.children[i];
        break;
      }
    }
    if (!overlay)
      overlay = flashComponent.createObject(target);
    overlay.flash(color, twice);
  }

  // ---- finding things in QField's form --------------------------------------

  function kidsOf(obj) {
    if (obj.children !== undefined)
      return obj.children;
    return obj.contentItem ? [obj.contentItem] : [];
  }

  function isFeatureForm(obj) {
    return typeof obj.valueChanged === 'function'
        && typeof obj.requestGeometry === 'function'
        && typeof obj.requestCancel === 'function'
        && obj.model !== undefined;
  }

  // A field's editor; nothing inside it is another field or form
  function isEditorLoader(obj) {
    return !!obj.objectName && obj.objectName.indexOf("attributeEditorLoader") === 0;
  }

  function isHooked(form) {
    for (let i = 0; i < hooks.length; i++)
      if (hooks[i].target === form)
        return true;
    return false;
  }

  function hookForm(form) {
    if (!form || isHooked(form))
      return false;
    hooks = hooks.concat([formHook.createObject(plugin, { target: form })]);
    Qt.callLater(scanEditors);
    return true;
  }

  // Forget forms QField has destroyed (e.g. a relation editor was rebuilt)
  function pruneHooks() {
    const alive = [];
    for (let i = 0; i < hooks.length; i++) {
      if (hooks[i].target)
        alive.push(hooks[i]);
      else
        hooks[i].destroy();
    }
    if (alive.length !== hooks.length)
      hooks = alive;
  }

  // Feature forms below obj that aren't hooked yet
  function collectForms(obj, out, depth) {
    if (!obj || depth > 15 || isHooked(obj))
      return;
    if (isFeatureForm(obj)) {
      out.push(obj);
      return;
    }
    if (isEditorLoader(obj))
      return;
    const kids = kidsOf(obj);
    for (let i = 0; i < kids.length; i++)
      collectForms(kids[i], out, depth + 1);
  }

  function findEditForm() {
    if (editForm || !featureListForm)
      return;
    const found = [];
    collectForms(featureListForm, found, 0);
    if (found.length > 0)
      editForm = found[0];
  }

  // Called whenever a popup opens or closes: hook any new child form
  function scanOverlay() {
    pruneHooks();
    const layer = overlayProbe.overlayItem;
    if (!layer)
      return;
    const kids = layer.children;
    const seen = [];
    for (let i = 0; i < kids.length; i++) {
      const popupItem = kids[i];
      seen.push(popupItem);
      if (overlaySeen.indexOf(popupItem) >= 0)
        continue;
      const found = [];
      collectForms(popupItem, found, 0);
      for (let j = 0; j < found.length; j++)
        if (hookForm(found[j]))
          log("now also listening to a child form (" + hooks.length + " forms)");
    }
    overlaySeen = seen;
  }

  function nameOf(field) {
    return field && field.name !== undefined ? field.name : String(field);
  }

  function isRangeLoader(obj) {
    const style = obj.config ? obj.config["Style"] : undefined;
    return obj.widget === "Range" && style !== "Slider" && !!obj.item;
  }

  function isSliderLoader(obj) {
    const style = obj.config ? obj.config["Style"] : undefined;
    return obj.widget === "Range" && style === "Slider" && !!obj.item;
  }

  function isCheckBoxLoader(obj) {
    return obj.widget === "CheckBox" && !!obj.item;
  }

  // Editor loaders in the form: for one field (Range, slider or CheckBox
  // widget), or with name === null every Range editor with + / - buttons
  function collectEditors(obj, name, out, depth) {
    if (!obj || depth > 80)
      return;
    if (isEditorLoader(obj)) {
      // don't search inside editors: keeps this fast on forms with many fields
      if (obj.field !== undefined) {
        if (name === null ? isRangeLoader(obj)
                          : nameOf(obj.field) === name
                            && (isRangeLoader(obj) || isSliderLoader(obj) || isCheckBoxLoader(obj)))
          out.push(obj);
      }
      return;
    }
    const kids = kidsOf(obj);
    for (let i = 0; i < kids.length; i++)
      collectEditors(kids[i], name, out, depth + 1);
  }

  // Range: its text box; CheckBox and slider: the whole field row (the loader's
  // holder, whose height doesn't depend on its own children, so an overlay can fill it)
  function flashTargetOf(loader) {
    if (loader.widget === "CheckBox" || isSliderLoader(loader))
      return loader.parent || loader.item;
    return textBoxOf(loader.item);
  }

  // The slider inside a slider-style Range editor (QField wraps it in an Item)
  function sliderOf(editor) {
    const stack = [{ o: editor, d: 0 }];
    while (stack.length) {
      const e = stack.pop();
      if (e.o !== editor && typeof e.o.pressed === "boolean" && e.o.snapMode !== undefined && e.o.position !== undefined)
        return e.o;
      if (e.d < 5) {
        const kids = kidsOf(e.o);
        for (let i = 0; i < kids.length; i++)
          stack.push({ o: kids[i], d: e.d + 1 });
      }
    }
    return null;
  }

  // Same rules as QField's checkbox editor
  function isChecked(editor, v) {
    if (v === undefined || v === null)
      return false;
    if (editor && editor.isBool)
      return typeof v === "string" ? v.toLowerCase() === "true" : !!v;
    const checkedState = editor && editor.checkedState !== undefined ? editor.checkedState : 1;
    return String(v) === String(checkedState);
  }

  // The text box inside a Range editor (falls back to the whole editor)
  function textBoxOf(editor) {
    const stack = [editor];
    while (stack.length) {
      const o = stack.pop();
      if (o !== editor && o.suffixText !== undefined && o.visible)
        return o;
      const kids = kidsOf(o);
      for (let i = 0; i < kids.length; i++)
        stack.push(kids[i]);
    }
    return editor;
  }

  function toNumber(v) {
    if (v === undefined || v === null || v === "")
      return -Infinity;  // going from empty to a number counts as "up"
    const n = Number(v);
    return isNaN(n) ? NaN : n;
  }

  function clearJustChanged() {
    justChanged = null;
  }

  function handleChange(form, field, oldValue, newValue) {
    if (!form)
      return;
    const name = nameOf(field);
    justChanged = { form: form, name: name };
    Qt.callLater(clearJustChanged);

    const loaders = [];
    collectEditors(form, name, loaders, 0);
    if (loaders.length === 0)
      return;  // not a Range or CheckBox widget

    if (isSliderLoader(loaders[0])) {
      sliderChanged(form, loaders, oldValue);
      return;
    }

    let up;
    if (loaders[0].widget === "CheckBox") {
      if (!settings.checkboxEnabled)
        return;
      up = isChecked(loaders[0].item, newValue);
      if (up === isChecked(loaders[0].item, oldValue))
        return;
    } else {
      const before = toNumber(oldValue);
      const after = toNumber(newValue);
      if (isNaN(before) || isNaN(after) || before === after)
        return;
      up = after > before;
    }
    cue(form, loaders, up);
  }

  function cue(form, loaders, up) {
    if (settings.flashEnabled) {
      if (settings.flashArea === "form")
        flash(form, up);
      else
        for (let i = 0; i < loaders.length; i++)
          flash(flashTargetOf(loaders[i]), up);
    }
    feedback(up);
  }

  // ---- slider fields: one cue per drag, when the slider is let go ------------

  function sliderChanged(form, loaders, oldValue) {
    if (!settings.sliderEnabled)
      return;
    const g = sliderGesture;
    if (g && g.form === form && g.loaders[0] === loaders[0])
      return;  // the same drag: wait until it is let go
    const slider = sliderOf(loaders[0].item);
    if (!slider || !slider.pressed)
      return;  // not moved by hand (e.g. QField filling in the field)
    if (g)
      finishSlider();
    sliderGesture = { form: form, loaders: loaders, slider: slider, start: oldValue };
  }

  // Compare where the drag started with where it was let go
  function finishSlider() {
    const g = sliderGesture;
    sliderGesture = null;
    sliderSettle.stop();
    if (!g || !settings.sliderEnabled)
      return;
    try {
      const before = toNumber(g.start);
      const after = toNumber(g.loaders[0].value);
      if (isNaN(before) || isNaN(after) || before === after)
        return;  // let go where it started
      cue(g.form, g.loaders, after > before);
    } catch (e) {
      // the form was closed while dragging
    }
  }

  // ---- + / - pressed at the field's limit ----------------------------------
  // QField's + / - buttons still ask for the clamped value at the limit; the
  // form ignores it because nothing changes, so it never reaches handleChange.

  // The + / - buttons inside a Range editor (to tell holding from tapping)
  function buttonsOf(editor) {
    const out = [];
    const stack = [{ o: editor, d: 0 }];
    while (stack.length) {
      const e = stack.pop();
      if (e.o !== editor && e.o.iconSource !== undefined && typeof e.o.pressed === "boolean")
        out.push(e.o);
      if (e.d < 3) {
        const kids = kidsOf(e.o);
        for (let i = 0; i < kids.length; i++)
          stack.push({ o: kids[i], d: e.d + 1 });
      }
    }
    return out;
  }

  // Listen to the Range editors of open forms; forget destroyed ones
  function scanEditors() {
    const alive = [];
    for (let i = 0; i < editorHooks.length; i++) {
      if (editorHooks[i].target)
        alive.push(editorHooks[i]);
      else
        editorHooks[i].destroy();
    }
    if (settings.limitEnabled) {
      for (let i = 0; i < hooks.length; i++) {
        const form = hooks[i].target;
        if (!form || !form.visible)
          continue;
        const loaders = [];
        collectEditors(form, null, loaders, 0);
        for (let j = 0; j < loaders.length; j++) {
          const editor = loaders[j].item;
          if (alive.some(h => h.target === editor))
            continue;
          alive.push(editorHook.createObject(plugin, {
            target: editor, loader: loaders[j], form: form, buttons: buttonsOf(editor)
          }));
        }
      }
    }
    editorHooks = alive;
  }

  function handleRequest(hook, value, isNull) {
    const loader = hook.loader;
    const editor = hook.target;
    if (!settings.limitEnabled || isNull || !loader || !editor)
      return;
    // the form has just taken this value: a real change (handleChange did it)
    if (justChanged && justChanged.form === hook.form && justChanged.name === nameOf(loader.field))
      return;
    const v = Number(value);
    if (isNaN(v) || v !== toNumber(loader.value))
      return;  // the form applies it next: a real change
    const atMax = Number.isFinite(editor.max) && v >= editor.max;
    const atMin = Number.isFinite(editor.min) && v <= editor.min;
    if (!atMax && !atMin)
      return;
    // holding + / - repeats the press: warn once per hold
    if (hook.buttons.some(b => b.pressed)) {
      const now = Date.now();
      const repeated = now - hook.lastHeldAt < 700;
      hook.lastHeldAt = now;
      if (repeated)
        return;
    }
    limitFeedback(settings.flashArea === "form" ? hook.form : textBoxOf(editor));
  }
}
