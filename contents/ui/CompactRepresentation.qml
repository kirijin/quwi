import QtQuick
import QtQuick.Layouts

import org.kde.kirigami as Kirigami

Item {
    id: compact

    // Panel tokens built in main.qml: one per ticked provider.
    // Each token: {id, slugText, amountText, widestText, dim}.
    property var tokens: []
    property string numericFont: "monospace"
    property string panelIndicator: "none"

    signal providerClicked(string pid)

    function accentFor(f) {
        if (f < 0) return "#808080";
        return f < 0.20 ? Kirigami.Theme.negativeTextColor
             : (f < 0.50 ? Kirigami.Theme.neutralTextColor : Kirigami.Theme.positiveTextColor);
    }

    readonly property real indBarW: panelIndicator === "circle" ? 14 : 3
    readonly property bool indSide: panelIndicator === "circle" || panelIndicator === "left" || panelIndicator === "right"
    readonly property bool indUnder: panelIndicator === "under"
    readonly property bool indAbove: panelIndicator === "above"

    // Panel containment sizes applets from Layout.* of the representation
    // (develop.kde.org widget setup/examples), not implicitWidth alone.
    // Width is fixed by TextMetrics over each token's widest probed
    // string, so digit-count changes never resize the widget.
    // Padding: 1x smallSpacing total.
    readonly property real contentWidth: tokensRow.implicitWidth + Kirigami.Units.smallSpacing

    implicitWidth: contentWidth
    implicitHeight: Kirigami.Units.gridUnit
    Layout.preferredWidth: contentWidth
    Layout.minimumWidth: contentWidth

    Row {
        id: tokensRow
        anchors.centerIn: parent
        spacing: Kirigami.Units.largeSpacing

        Repeater {
            model: compact.tokens

            Item {
                id: tokenRow

                readonly property var token: modelData
                readonly property string accentColor: compact.accentFor(token.frac === undefined ? -1 : token.frac)

                implicitWidth: amountMetrics.width
                    + (token.slugText ? slugMetrics.width + tokenRowInner.spacing : 0)
                    + (compact.indSide ? compact.indBarW + tokenRowInner.spacing : 0)
                implicitHeight: amountLabel.implicitHeight + ((compact.indUnder || compact.indAbove) ? 5 : 0)

                TextMetrics {
                    id: amountMetrics
                    font: amountLabel.font
                    text: token.widestText || ""
                }

                TextMetrics {
                    id: slugMetrics
                    font: slugLabel.font
                    text: token.slugText || ""
                }

                Row {
                    id: tokenRowInner
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.horizontalCenter: parent.horizontalCenter
                    spacing: Kirigami.Units.smallSpacing

                    Text {
                        id: slugLabel
                        text: tokenRow.token.slugText || ""
                        visible: (tokenRow.token.slugText || "") !== ""
                        color: Kirigami.Theme.textColor
                        opacity: 0.6
                        font.pixelSize: ((Kirigami.Units.fontSize * 5) / 4) | 0
                        font.bold: true
                        verticalAlignment: Text.AlignVCenter
                    }

                    Item {
                        visible: compact.panelIndicator === "circle" || compact.panelIndicator === "left"
                        implicitWidth: compact.indBarW
                        implicitHeight: amountLabel.implicitHeight

                        Canvas {
                            visible: compact.panelIndicator === "circle"
                            anchors.centerIn: parent
                            width: 14
                            height: 14
                            property real fracVal: tokenRow.token.frac === undefined ? -1 : tokenRow.token.frac
                            onFracValChanged: requestPaint()
                            onPaint: {
                                var ctx = getContext("2d");
                                ctx.reset();
                                ctx.lineWidth = 2.5;
                                ctx.strokeStyle = Qt.rgba(Kirigami.Theme.textColor.r, Kirigami.Theme.textColor.g, Kirigami.Theme.textColor.b, 0.25);
                                ctx.beginPath();
                                ctx.arc(7, 7, 5.5, 0, Math.PI * 2);
                                ctx.stroke();
                                if (fracVal >= 0) {
                                    ctx.strokeStyle = tokenRow.accentColor;
                                    ctx.lineCap = "round";
                                    ctx.beginPath();
                                    ctx.arc(7, 7, 5.5, 0, Math.PI * 2 * Math.min(1, fracVal));
                                    ctx.stroke();
                                }
                            }
                            Component.onCompleted: requestPaint()
                        }

                        Rectangle {
                            visible: compact.panelIndicator === "left"
                            anchors.fill: parent
                            radius: 1.5
                            color: Kirigami.Theme.textColor
                            opacity: 0.25
                        }

                        Rectangle {
                            visible: compact.panelIndicator === "left" && tokenRow.token.frac >= 0
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.bottom: parent.bottom
                            height: parent.height * Math.max(0, Math.min(1, tokenRow.token.frac || 0))
                            radius: 1.5
                            color: tokenRow.accentColor
                        }
                    }

                    Text {
                        id: amountLabel
                        text: tokenRow.token.amountText || "$--"
                        color: Kirigami.Theme.textColor
                        opacity: tokenRow.token.dim ? 0.55 : 1.0
                        font.family: compact.numericFont
                        font.pixelSize: ((Kirigami.Units.fontSize * 5) / 4) | 0
                        font.bold: true
                        verticalAlignment: Text.AlignVCenter
                    }

                    Item {
                        visible: compact.panelIndicator === "right"
                        implicitWidth: compact.indBarW
                        implicitHeight: amountLabel.implicitHeight

                        Rectangle {
                            anchors.fill: parent
                            radius: 1.5
                            color: Kirigami.Theme.textColor
                            opacity: 0.25
                        }

                        Rectangle {
                            visible: tokenRow.token.frac >= 0
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.bottom: parent.bottom
                            height: parent.height * Math.max(0, Math.min(1, tokenRow.token.frac || 0))
                            radius: 1.5
                            color: tokenRow.accentColor
                        }
                    }
                }

                Item {
                    visible: compact.indUnder
                    x: tokenRowInner.x + amountLabel.x
                    anchors.top: tokenRowInner.bottom
                    anchors.topMargin: 2
                    width: amountMetrics.width
                    height: 3

                    Rectangle {
                        anchors.fill: parent
                        radius: 1.5
                        color: Kirigami.Theme.textColor
                        opacity: 0.25
                    }

                    Rectangle {
                        anchors.left: parent.left
                        anchors.top: parent.top
                        anchors.bottom: parent.bottom
                        width: parent.width * (tokenRow.token.frac >= 0 ? Math.max(0, Math.min(1, tokenRow.token.frac)) : 0)
                        radius: 1.5
                        color: tokenRow.accentColor
                    }
                }

                Item {
                    visible: compact.indAbove
                    x: tokenRowInner.x + amountLabel.x
                    anchors.bottom: tokenRowInner.top
                    anchors.bottomMargin: 2
                    width: amountMetrics.width
                    height: 3

                    Rectangle {
                        anchors.fill: parent
                        radius: 1.5
                        color: Kirigami.Theme.textColor
                        opacity: 0.25
                    }

                    Rectangle {
                        anchors.left: parent.left
                        anchors.top: parent.top
                        anchors.bottom: parent.bottom
                        width: parent.width * (tokenRow.token.frac >= 0 ? Math.max(0, Math.min(1, tokenRow.token.frac)) : 0)
                        radius: 1.5
                        color: tokenRow.accentColor
                    }
                }

                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: compact.providerClicked(tokenRow.token.id)
                }
            }
        }
    }
}
