import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

Panel {
  id: root
  moduleName: "b1n.monitor-sefaz"
  ipcTarget: "b1n.monitor-sefaz"

  property var anchorItem: null
  // A barra identifica o painel pelo widget montado no slot (BarWidget.qml).
  property var hostWidget: null
  readonly property var barIdentity: hostWidget || root

  readonly property string portalUrl: "https://www.nfe.fazenda.gov.br/portal/disponibilidade.aspx"
  readonly property string helperPath: decodeURIComponent(String(Qt.resolvedUrl("sefaz.py")).replace(/^file:\/\//, ""))

  // ---- Configuração (shell.json, via Setup › Bar ou omarchy bar set).
  readonly property var ufsValidas: ["AC", "AL", "AM", "AP", "BA", "CE", "DF", "ES", "GO", "MA", "MG", "MS", "MT", "PA", "PB", "PE", "PI", "PR", "RJ", "RN", "RO", "RR", "RS", "SC", "SE", "SP", "TO"]
  readonly property string ufPrincipal: {
    var uf = String(setting("estadoPrincipal", "SP")).trim().toUpperCase()
    return ufsValidas.indexOf(uf) >= 0 ? uf : "SP"
  }
  readonly property var acompanhados: {
    var lista = [ufPrincipal]
    var partes = String(setting("acompanhados", "")).toUpperCase().split(/[^A-Z]+/)
    for (var i = 0; i < partes.length; i++) {
      var uf = partes[i]
      if (ufsValidas.indexOf(uf) >= 0 && lista.indexOf(uf) < 0) lista.push(uf)
    }
    return lista
  }
  readonly property int intervaloMinutos: {
    var n = parseInt(String(setting("intervaloMinutos", 2)), 10)
    return isFinite(n) ? Math.max(1, Math.min(60, n)) : 2
  }
  readonly property bool mostrarTodos: String(setting("mostrarTodos", true)) !== "false"
  readonly property bool notificar: String(setting("notificar", true)) !== "false"

  // ---- Estado.
  property var dados: null          // última resposta boa (fica visível se uma consulta falhar)
  property string erro: ""
  property bool consultando: false
  property var ultimoStatus: ({})   // UF -> rótulo, para notificar mudanças
  property double agora: Date.now()

  readonly property var principal: dados && dados.ufs ? dados.ufs[ufPrincipal] : null
  readonly property string statusPrincipal: principal ? principal.status : (dados ? "cinza" : "carregando")

  // ---- Cores: seguem o tema do Omarchy.
  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family
  readonly property color dim: Qt.darker(foreground, 1.5)
  function corStatus(status, base) {
    if (status === "vermelho") return Commons.Color.urgent
    if (status === "amarelo") return Commons.Color.warning
    if (status === "verde") return base
    return Qt.darker(base, 1.6)
  }
  readonly property color barColor: {
    var base = bar ? bar.barForeground : Commons.Color.foreground
    if (erro !== "" && !dados) return Qt.darker(base, 1.6)
    return corStatus(statusPrincipal, base)
  }
  function marca(status) {
    if (status === "vermelho") return "󰅙"   // nf-md-close_circle
    if (status === "amarelo") return "󰀦"    // nf-md-alert
    if (status === "verde") return "󰄬"      // nf-md-check
    if (status === "carregando") return "󰔟"  // nf-md-timer_sand
    return "󰘥"                               // nf-md-help_circle_outline
  }

  readonly property string idadeTexto: {
    if (!dados || !dados.consultadoEm) return ""
    var min = Math.floor((agora / 1000 - dados.consultadoEm) / 60)
    return min < 1 ? "agora" : "há " + min + " min"
  }
  readonly property string tooltip: {
    if (!principal) return erro !== "" ? "SEFAZ: " + erro : "SEFAZ: consultando…"
    return "SEFAZ " + ufPrincipal + ": " + principal.rotulo + "\n" + principal.resumo
  }

  // ---- Ciclo do painel.
  function open() { root.controller.show() }
  function close() { root.controller.hide() }
  function toggle() { root.opened ? root.close() : root.open() }
  function switchPanel(direction) {
    if (root.bar && typeof root.bar.switchPanelFrom === "function")
      return root.bar.switchPanelFrom(root.barIdentity, direction)
    return false
  }

  // ---- Consulta.
  function refresh() {
    if (consultando) return
    // StdioCollector.text é somente leitura: o Process zera a saída sozinho.
    consulta.command = ["python3", "-I", helperPath]
    consultando = true
    vigia.restart()
    consulta.running = true
  }

  // Fecha uma consulta, tenha ela terminado bem, mal ou nem começado.
  function terminar(exitCode) {
    if (!consultando) return
    consultando = false
    vigia.stop()
    var out = String(saida.text || "").trim()
    if (out === "") {
      var err = String(saidaErro.text || "").trim().split("\n").pop()
      erro = exitCode < 0 ? "não foi possível executar o python3"
                          : "o leitor terminou sem resposta" + (err !== "" ? ": " + err : "")
      return
    }
    aplicar(out)
  }

  function aplicar(texto) {
    var r
    try { r = JSON.parse(texto) } catch (e) { r = { ok: false, erro: "resposta inválida do leitor" } }
    if (!r || r.ok !== true) {
      erro = r && r.erro ? String(r.erro) : "falha ao consultar o portal"
      return
    }
    erro = ""
    dados = r
    verificarMudancas()
  }

  function verificarMudancas() {
    var anterior = ultimoStatus
    var novo = {}
    for (var i = 0; i < acompanhados.length; i++) {
      var uf = acompanhados[i]
      var info = dados.ufs[uf]
      if (!info) continue
      novo[uf] = info.rotulo
      if (notificar && anterior[uf] !== undefined && anterior[uf] !== info.rotulo)
        notificarMudanca(info)
    }
    ultimoStatus = novo
  }

  function notificarMudanca(info) {
    var urgencia = info.status === "vermelho" ? "critical" : "normal"
    Util.execArgv(["omarchy-notification-send", "-g", marca(info.status), "-u", urgencia,
                   "SEFAZ " + info.uf + ": " + info.rotulo, info.resumo,
                   "--action", "Abrir portal", "xdg-open", portalUrl])
  }

  // Mudou a lista de UFs: a próxima mudança vale a partir do que já se sabe.
  onAcompanhadosChanged: if (dados) verificarMudancas()

  Process {
    id: consulta
    running: false
    stdout: StdioCollector { id: saida; waitForEnd: true }
    stderr: StdioCollector { id: saidaErro; waitForEnd: true }
    onExited: function(exitCode) { root.terminar(exitCode) }
    // Se o processo nem chegar a rodar, "exited" não vem.
    onRunningChanged: if (!running) Qt.callLater(function() { root.terminar(-1) })
  }

  // Limite de segurança: o leitor tem o próprio limite de 75 s.
  Timer {
    id: vigia
    interval: 90 * 1000
    onTriggered: {
      if (!root.consultando) return
      consulta.running = false
      root.consultando = false
      root.erro = "o portal não respondeu em 90 s"
    }
  }

  Timer {
    interval: root.intervaloMinutos * 60 * 1000
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: root.refresh()
  }

  // Atualiza o "há N min" enquanto o painel está aberto.
  Timer {
    interval: 30 * 1000
    running: root.opened
    repeat: true
    triggeredOnStart: true
    onTriggered: root.agora = Date.now()
  }

  // ---- Interface.
  function rotuloCurto(info) {
    if (!info) return "—"
    if (info.rotulo === "Parcialmente fora") return "Parcial"
    if (info.rotulo === "Fora do ar") return "Fora"
    if (info.rotulo === "Sem dados") return "Sem dados"
    return info.rotulo
  }

  function statusServico(estado) {
    return estado === "fora" ? "vermelho" : (estado === "instavel" ? "amarelo" : "verde")
  }
  function textoServico(estado) {
    return estado === "fora" ? "Fora" : (estado === "instavel" ? "Instável" : "Normal")
  }
  function statusResumo(texto) {
    return texto === "Fora" ? "vermelho" : (texto === "Instável" ? "amarelo" : (texto === "OK" ? "verde" : "cinza"))
  }

  KeyboardPanel {
    id: panel
    anchorItem: root.anchorItem
    owner: root.barIdentity
    bar: root.bar
    open: root.opened
    centerOnBar: false
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Style.space(380))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight)

    content: PanelKeyCatcher {
      implicitHeight: coluna.implicitHeight
      anchors.fill: parent
      onCloseRequested: root.close()
      onReturnRequested: root.refresh()
      onTabRequested: function(direction) { root.switchPanel(direction) }

      Flickable {
        id: rolagem
        anchors.fill: parent
        contentWidth: width
        contentHeight: coluna.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        interactive: contentHeight > height

        Column {
          id: coluna
          width: rolagem.width
          spacing: Style.space(10)

          // Cabeçalho: UF principal + ações.
          Item {
            width: parent.width
            height: Math.max(cabecalho.implicitHeight, acoes.implicitHeight)

            Text {
              id: iconeGrande
              anchors.left: parent.left
              anchors.verticalCenter: parent.verticalCenter
              text: root.marca(root.statusPrincipal)
              color: root.corStatus(root.statusPrincipal, root.foreground)
              font.family: root.fontFamily
              font.pixelSize: Style.font.display
            }
            Column {
              id: cabecalho
              anchors.left: iconeGrande.right
              anchors.leftMargin: Style.space(12)
              anchors.right: acoes.left
              anchors.rightMargin: Style.space(8)
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(2)
              Text {
                width: parent.width
                textFormat: Text.PlainText
                text: "SEFAZ " + root.ufPrincipal + (root.principal ? " · " + root.principal.rotulo : "")
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.title
                font.bold: true
                elide: Text.ElideRight
              }
              Text {
                width: parent.width
                textFormat: Text.PlainText
                text: root.principal ? root.principal.resumo : (root.erro !== "" ? root.erro : "Consultando o portal…")
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
                wrapMode: Text.Wrap
              }
              Text {
                width: parent.width
                textFormat: Text.PlainText
                visible: text !== ""
                text: {
                  var partes = []
                  if (root.dados && root.dados.hora) partes.push("Portal " + root.dados.hora)
                  if (root.idadeTexto !== "") partes.push("consultado " + root.idadeTexto)
                  if (root.consultando) partes.push("atualizando…")
                  return partes.join(" · ")
                }
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
              }
            }
            Row {
              id: acoes
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(4)
              PanelActionButton {
                iconText: "󰑐"  // nf-md-refresh
                tooltipText: "Atualizar"
                foreground: root.foreground
                fontFamily: root.fontFamily
                enabled: !root.consultando
                onClicked: root.refresh()
              }
              PanelActionButton {
                iconText: "󰏌"  // nf-md-open_in_new
                tooltipText: "Abrir portal"
                foreground: root.foreground
                fontFamily: root.fontFamily
                onClicked: { Util.execArgv(["xdg-open", root.portalUrl]); root.close() }
              }
            }
          }

          // Erro com dados antigos ainda na tela.
          Text {
            visible: root.erro !== "" && root.dados !== null
            width: parent.width
            textFormat: Text.PlainText
            text: "Última consulta falhou: " + root.erro
            color: Commons.Color.warning
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            wrapMode: Text.Wrap
          }

          PanelSeparator { width: parent.width; foreground: root.foreground; visible: root.principal !== null }
          PanelSectionHeader {
            visible: root.principal !== null
            text: root.principal ? "SERVIÇOS · AUTORIZADOR " + root.principal.autorizador : ""
            foreground: root.foreground
            fontFamily: root.fontFamily
          }
          Column {
            width: parent.width
            visible: root.principal !== null
            Repeater {
              model: root.principal ? root.principal.servicos : []
              delegate: LinhaStatus {
                required property var modelData
                titulo: modelData.nome
                readonly property string status: root.statusServico(modelData.estado)
                glifo: root.marca(status)
                cor: root.corStatus(status, root.foreground)
                foreground: root.foreground
                dim: root.dim
                fontFamily: root.fontFamily
                estado: root.textoServico(modelData.estado)
              }
            }
          }

          PanelSeparator { width: parent.width; foreground: root.foreground; visible: root.dados !== null && root.acompanhados.length > 1 }
          PanelSectionHeader {
            visible: root.dados !== null && root.acompanhados.length > 1
            text: "UFS ACOMPANHADAS"
            foreground: root.foreground
            fontFamily: root.fontFamily
          }
          Column {
            width: parent.width
            visible: root.dados !== null && root.acompanhados.length > 1
            Repeater {
              model: root.dados ? root.acompanhados.slice(1) : []
              delegate: LinhaStatus {
                required property var modelData
                readonly property var info: root.dados && root.dados.ufs ? root.dados.ufs[modelData] : null
                titulo: info ? info.uf + " · " + info.nome : modelData
                subtitulo: info ? info.resumo : ""
                readonly property string status: info ? info.status : "cinza"
                glifo: root.marca(status)
                cor: root.corStatus(status, root.foreground)
                foreground: root.foreground
                dim: root.dim
                fontFamily: root.fontFamily
                estado: info ? info.rotulo : "—"
              }
            }
          }

          // Todos os estados, em grade.
          PanelSeparator { width: parent.width; foreground: root.foreground; visible: root.mostrarTodos && root.dados !== null }
          PanelSectionHeader {
            visible: root.mostrarTodos && root.dados !== null
            text: "TODOS OS ESTADOS"
            foreground: root.foreground
            fontFamily: root.fontFamily
          }
          Grid {
            id: grade
            visible: root.mostrarTodos && root.dados !== null
            width: parent.width
            columns: 3
            rowSpacing: Style.space(4)
            Repeater {
              model: root.dados && root.dados.ufs ? root.ufsValidas : []
              delegate: Item {
                required property var modelData
                readonly property var info: root.dados.ufs[modelData] || null
                readonly property string status: info ? info.status : "cinza"
                readonly property color cor: root.corStatus(status, root.foreground)
                width: grade.width / grade.columns
                height: celula.implicitHeight
                Row {
                  id: celula
                  spacing: Style.space(6)
                  Text {
                    width: Style.space(16)
                    textFormat: Text.PlainText
                    text: root.marca(parent.parent.status)
                    color: parent.parent.cor
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.body
                  }
                  Text {
                    textFormat: Text.PlainText
                    text: parent.parent.modelData
                    color: root.foreground
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.body
                    font.bold: parent.parent.modelData === root.ufPrincipal
                  }
                  Text {
                    textFormat: Text.PlainText
                    text: root.rotuloCurto(parent.parent.info)
                    color: parent.parent.cor
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                    anchors.verticalCenter: parent.verticalCenter
                  }
                }
              }
            }
          }

          PanelSeparator { width: parent.width; foreground: root.foreground; visible: root.principal !== null }
          PanelSectionHeader {
            visible: root.principal !== null
            text: "CONTINGÊNCIA"
            foreground: root.foreground
            fontFamily: root.fontFamily
          }
          Column {
            width: parent.width
            visible: root.principal !== null
            Repeater {
              model: root.dados && root.dados.autorizadores ? ["SVC-AN", "SVC-RS"] : []
              delegate: LinhaStatus {
                required property var modelData
                readonly property string resumo: root.dados.autorizadores[modelData] || "--"
                titulo: modelData + (root.principal && root.principal.contingencia === modelData ? "  (contingência de " + root.ufPrincipal + ")" : "")
                readonly property string status: root.statusResumo(resumo)
                glifo: root.marca(status)
                cor: root.corStatus(status, root.foreground)
                foreground: root.foreground
                dim: root.dim
                fontFamily: root.fontFamily
                estado: resumo === "--" ? "Sem dados" : resumo
              }
            }
          }

          Text {
            width: parent.width
            textFormat: Text.PlainText
            text: "Clique do meio na barra atualiza · direito abre o portal"
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            horizontalAlignment: Text.AlignHCenter
          }
        }
      }
    }
  }
}
