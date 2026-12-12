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

  readonly property var painel: panelLoader.item
  readonly property bool mostrarBandeira: String(root.setting("mostrarBandeira", true)) !== "false"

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

  // Botão próprio (em vez do BarIconButton, que reduz tudo a um ícone de
  // 12 px): glifo da situação, na cor dela, e a bandeira da UF principal.
  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: ""
    labelVisible: false
    hasVisualContent: true
    fixedWidth: root.vertical ? -1 : conteudo.width + Style.space(12)
    fixedHeight: root.vertical ? conteudo.height + Style.space(12) : -1
    tooltipText: root.painel && !root.opened ? root.painel.tooltip : ""

    onPressed: function(b) {
      if (b === Qt.MiddleButton) root.refresh()
      else if (b === Qt.RightButton) Util.execArgv(["xdg-open", "https://www.nfe.fazenda.gov.br/portal/disponibilidade.aspx"])
      else if (root.painel) root.painel.toggle()
    }

    Grid {
      id: conteudo
      anchors.centerIn: parent
      scale: button.pressScale
      columns: root.vertical ? 1 : 2
      spacing: Style.space(5)
      horizontalItemAlignment: Grid.AlignHCenter
      verticalItemAlignment: Grid.AlignVCenter

      Text {
        textFormat: Text.PlainText
        text: root.painel ? root.painel.marca(root.painel.statusPrincipal) : "󰔟"
        color: root.painel ? root.painel.barColor : (root.bar ? root.bar.barForeground : Commons.Color.foreground)
        font.family: root.bar ? root.bar.fontFamily : Style.font.family
        font.pixelSize: Style.bar.iconFont
      }
      Bandeira {
        visible: root.mostrarBandeira && root.painel !== null
        source: root.painel ? root.painel.bandeira(root.painel.ufPrincipal) : ""
        altura: Math.round(Style.bar.iconFont * 0.95)
        foreground: root.bar ? root.bar.barForeground : Commons.Color.foreground
      }
    }
  }
}
