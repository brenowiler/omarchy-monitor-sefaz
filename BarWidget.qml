import QtQuick
import qs.Commons
import qs.Ui

BarWidget {
  id: root
  moduleName: "b1n.monitor-sefaz"

  function injectPanel() {
    var target = panelLoader.item
    if (!target) return
    if ("bar" in target) target.bar = root.bar
    if ("settings" in target) target.settings = root.settings
    if ("anchorItem" in target) target.anchorItem = button
    if ("hostWidget" in target) target.hostWidget = root
  }

  function refresh() {
    if (panelLoader.item && panelLoader.item.refresh) panelLoader.item.refresh()
  }

  // Contrato que a barra usa para abrir/fechar e trocar de painel.
  readonly property bool opened: panelLoader.item ? panelLoader.item.opened === true : false
  readonly property bool popoutSwitchClosing: panelLoader.item ? panelLoader.item.popoutSwitchClosing === true : false

  function open() { if (panelLoader.item) panelLoader.item.open() }
  function close() { if (panelLoader.item) panelLoader.item.close() }
  function closeForPopoutSwitch() { if (panelLoader.item) panelLoader.item.closeForPopoutSwitch() }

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

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: "󰈙"  // nf-md-file_document
    labelText: panelLoader.item && String(root.setting("mostrarUf", true)) !== "false" && !root.vertical ? panelLoader.item.ufPrincipal : ""
    foreground: panelLoader.item ? panelLoader.item.barColor : (root.bar ? root.bar.barForeground : Commons.Color.foreground)
    slotSize: Style.bar.statusSlot
    tooltipText: panelLoader.item && !root.opened ? panelLoader.item.tooltip : ""

    onPressed: function(b) {
      if (b === Qt.MiddleButton) root.refresh()
      else if (b === Qt.RightButton) Util.execArgv(["xdg-open", "https://www.nfe.fazenda.gov.br/portal/disponibilidade.aspx"])
      else if (panelLoader.item) panelLoader.item.toggle()
    }
  }
}
