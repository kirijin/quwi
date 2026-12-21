import QtQuick
import qs.Commons
import qs.Ui

// Omarchy shell bar widget for quwi. Thin host following the first-party
// pattern: the button lives here, all data and the detail panel live in
// Panel.qml (loaded once, shared identity for the bar's popout coordinator).
BarWidget {
  id: root
  moduleName: "kirijin.quwi"

  readonly property var panelItem: panelLoader.item

  readonly property var panelTokens: panelItem ? panelItem.panelTokens : []
  readonly property string panelIndicator: (root.panelItem && root.panelItem.config && root.panelItem.config.display && root.panelItem.config.display.panelIndicator) || "none"
  readonly property string barText: panelTokens.map(function (t) {
    return ((t.slugText || "") !== "" ? t.slugText + " " : "") + (t.amountText || "");
  }).join(" · ")

  // The plugin clone carries the shared core at its root-relative path.
  // The panel uses this only when the installed core cannot start.
  // Empty = no fallback.
  readonly property string bundledHelper: urlToPath(Qt.resolvedUrl("../../contents/code/fetch_quota.py"))

  function urlToPath(u) {
    var s = String(u)
    if (s.indexOf("file://") !== 0) return ""
    try { return s.substring(7).split("/").map(decodeURIComponent).join("/") }
    catch (e) { return "" }
  }

  function injectPanel() {
    var target = panelLoader.item
    if (!target) return
    if ("bar" in target) target.bar = root.bar
    if ("settings" in target) target.settings = root.settings
    if ("anchorItem" in target) target.anchorItem = button
    if ("hostWidget" in target) target.hostWidget = root
    if ("bundledHelper" in target) target.bundledHelper = root.bundledHelper
  }

  function refresh() {
    if (panelItem && panelItem.refresh) panelItem.refresh(false)
  }

  function refreshForce() {
    if (panelItem && panelItem.refresh) panelItem.refresh(true)
  }

  function togglePanel() {
    if (panelItem && panelItem.toggle) panelItem.toggle()
  }

  // Shape contract for shell summon/hide/toggle routing: Bar.findPanelWidget
  // requires open/close/opened on the bar-widget root.
  readonly property bool opened: panelItem ? panelItem.opened === true : false

  function open() {
    if (panelItem && panelItem.open) panelItem.open()
  }

  function close() {
    if (panelItem && panelItem.close) panelItem.close()
  }

  readonly property bool popoutSwitchClosing: panelItem ? panelItem.popoutSwitchClosing === true : false

  function closeForPopoutSwitch() {
    if (panelItem) panelItem.closeForPopoutSwitch()
  }

  // Open-panel mark extent, centered with the same rounded width the bar
  // uses for the mark (same hint pattern as the first-party widgets).
  readonly property real markExtent: Math.round(contentRow.implicitWidth)
  readonly property real openPanelIndicatorWidth: markExtent

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  onBarChanged: injectPanel()
  onSettingsChanged: injectPanel()

  Loader {
    id: panelLoader
    active: true
    source: Qt.resolvedUrl("Panel.qml")
    visible: false
    onLoaded: {
      root.injectPanel()
      Qt.callLater(root.injectPanel)
    }
  }

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.barText
    labelVisible: false
    fixedWidth: root.vertical ? -1 : contentRow.implicitWidth + button.scaledHorizontalMargin * 2
    foreground: root.bar ? root.bar.barForeground : Commons.Color.foreground
    tooltipText: ""
    Accessible.name: "Quwi quota"

    onPressed: function (b) {
      if (b === Qt.MiddleButton) root.refreshForce()
      else if (b === Qt.RightButton) {
        if (root.panelItem && root.panelItem.toggleSettings) root.panelItem.toggleSettings()
        else root.togglePanel()
      } else root.togglePanel()
    }

    Row {
      id: contentRow
      x: Math.round((parent.width - root.markExtent) / 2)
      anchors.verticalCenter: parent.verticalCenter
      spacing: 8

      Repeater {
        model: root.panelTokens

        Row {
          spacing: 4

          Text {
            visible: (modelData.slugText || "") !== ""
            text: modelData.slugText || ""
            textFormat: Text.PlainText
            color: button.foreground
            opacity: 0.6
            font.family: button.fontFamily
            font.pixelSize: button.fontSize
            font.bold: true
            anchors.verticalCenter: parent.verticalCenter
          }

          Item {
            visible: root.panelIndicator === "circle" || root.panelIndicator === "left"
            implicitWidth: root.panelIndicator === "circle" ? 14 : 3
            implicitHeight: amountLabel.implicitHeight

            Canvas {
              visible: root.panelIndicator === "circle"
              anchors.centerIn: parent
              width: 14
              height: 14
              property real fracVal: modelData.frac === undefined ? -1 : modelData.frac
              onFracValChanged: requestPaint()
              onPaint: {
                var ctx = getContext("2d");
                ctx.reset();
                ctx.lineWidth = 2.5;
                ctx.strokeStyle = Qt.rgba(button.foreground.r, button.foreground.g, button.foreground.b, 0.25);
                ctx.beginPath();
                ctx.arc(7, 7, 5.5, 0, Math.PI * 2);
                ctx.stroke();
                if (fracVal >= 0 && root.panelItem && root.panelItem.accentFor) {
                  ctx.strokeStyle = root.panelItem.accentFor(fracVal);
                  ctx.lineCap = "round";
                  ctx.beginPath();
                  ctx.arc(7, 7, 5.5, 0, Math.PI * 2 * Math.min(1, fracVal));
                  ctx.stroke();
                }
              }
              Component.onCompleted: requestPaint()
            }

            Rectangle {
              visible: root.panelIndicator === "left"
              anchors.fill: parent
              radius: 1.5
              color: button.foreground
              opacity: 0.25
            }

            Rectangle {
              visible: root.panelIndicator === "left" && modelData.frac >= 0
              anchors.left: parent.left
              anchors.right: parent.right
              anchors.bottom: parent.bottom
              height: parent.height * Math.max(0, Math.min(1, modelData.frac || 0))
              radius: 1.5
              color: root.panelItem ? root.panelItem.accentFor(modelData.frac) : button.foreground
            }
          }

          TextMetrics {
            id: amountReserve
            font.family: root.panelItem ? root.panelItem.numericFont : "monospace"
            font.pixelSize: button.fontSize
            font.bold: true
            text: modelData.widestText || ""
          }

          Text {
            id: amountLabel
            width: Math.max(implicitWidth, amountReserve.width)
            horizontalAlignment: Text.AlignHCenter
            text: modelData.amountText || "$--"
            textFormat: Text.PlainText
            color: button.foreground
            opacity: modelData.dim ? 0.55 : 1.0
            font.family: root.panelItem ? root.panelItem.numericFont : "monospace"
            font.pixelSize: button.fontSize
            font.bold: true
            anchors.verticalCenter: parent.verticalCenter
          }

          Item {
            visible: root.panelIndicator === "right"
            implicitWidth: 3
            implicitHeight: amountLabel.implicitHeight

            Rectangle {
              anchors.fill: parent
              radius: 1.5
              color: button.foreground
              opacity: 0.25
            }

            Rectangle {
              visible: modelData.frac >= 0
              anchors.left: parent.left
              anchors.right: parent.right
              anchors.bottom: parent.bottom
              height: parent.height * Math.max(0, Math.min(1, modelData.frac || 0))
              radius: 1.5
              color: root.panelItem ? root.panelItem.accentFor(modelData.frac) : button.foreground
            }
          }

          Item {
            visible: root.panelIndicator === "under"
            x: amountLabel.x
            anchors.top: amountLabel.bottom
            anchors.topMargin: 2
            width: amountLabel.implicitWidth
            height: 3

            Rectangle {
              anchors.fill: parent
              radius: 1.5
              color: button.foreground
              opacity: 0.25
            }

            Rectangle {
              anchors.left: parent.left
              anchors.top: parent.top
              anchors.bottom: parent.bottom
              width: parent.width * (modelData.frac >= 0 ? Math.max(0, Math.min(1, modelData.frac)) : 0)
              radius: 1.5
              color: root.panelItem ? root.panelItem.accentFor(modelData.frac) : button.foreground
            }
          }

          Item {
            visible: root.panelIndicator === "above"
            x: amountLabel.x
            anchors.bottom: amountLabel.top
            anchors.bottomMargin: 2
            width: amountLabel.implicitWidth
            height: 3

            Rectangle {
              anchors.fill: parent
              radius: 1.5
              color: button.foreground
              opacity: 0.25
            }

            Rectangle {
              anchors.left: parent.left
              anchors.top: parent.top
              anchors.bottom: parent.bottom
              width: parent.width * (modelData.frac >= 0 ? Math.max(0, Math.min(1, modelData.frac)) : 0)
              radius: 1.5
              color: root.panelItem ? root.panelItem.accentFor(modelData.frac) : button.foreground
            }
          }

          MouseArea {
            anchors.fill: parent
            cursorShape: Qt.PointingHandCursor
            onClicked: {
              if (root.panelItem) {
                root.panelItem.currentTab = modelData.id;
                if (root.panelItem.open) root.panelItem.open();
              }
            }
          }
        }
      }

      Text {
        visible: root.panelTokens.length === 0
        text: "Quwi"
        textFormat: Text.PlainText
        color: button.foreground
        font.family: button.fontFamily
        font.pixelSize: button.fontSize
        font.bold: true
        anchors.verticalCenter: parent.verticalCenter
      }
    }
  }
}
