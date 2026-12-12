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
  function caminhoLocal(relativo) {
    return decodeURIComponent(String(Qt.resolvedUrl(relativo)).replace(/^file:\/\//, ""))
  }
  readonly property string helperPath: caminhoLocal("sefaz.py")

  // ---- Configuração (shell.json, via Setup › Bar ou omarchy bar set).
  readonly property var ufsValidas: ["AC", "AL", "AM", "AP", "BA", "CE", "DF", "ES", "GO", "MA", "MG", "MS", "MT", "PA", "PB", "PE", "PI", "PR", "RJ", "RN", "RO", "RR", "RS", "SC", "SE", "SP", "TO"]
  readonly property var nomes: ({
    AC: "Acre", AL: "Alagoas", AM: "Amazonas", AP: "Amapá", BA: "Bahia", CE: "Ceará",
    DF: "Distrito Federal", ES: "Espírito Santo", GO: "Goiás", MA: "Maranhão",
    MG: "Minas Gerais", MS: "Mato Grosso do Sul", MT: "Mato Grosso", PA: "Pará",
    PB: "Paraíba", PE: "Pernambuco", PI: "Piauí", PR: "Paraná", RJ: "Rio de Janeiro",
    RN: "Rio Grande do Norte", RO: "Rondônia", RR: "Roraima", RS: "Rio Grande do Sul",
    SC: "Santa Catarina", SE: "Sergipe", SP: "São Paulo", TO: "Tocantins"
  })
  // Sem a sigla na grade, a ordem que faz sentido é a do nome.
  readonly property var ufsPorNome: ufsValidas.slice().sort(function(a, b) { return nomes[a].localeCompare(nomes[b], "pt-BR") })
  function bandeira(uf) { return Qt.resolvedUrl("bandeiras/" + String(uf).toLowerCase() + ".png") }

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

  // UF escolhida na grade do painel; vazio = a principal. Volta para a
  // principal sempre que o painel fecha.
  property string ufVista: ""
  readonly property string ufAtual: ufVista !== "" ? ufVista : ufPrincipal
  readonly property bool vendoOutra: ufAtual !== ufPrincipal

  readonly property var principal: dados && dados.ufs ? dados.ufs[ufPrincipal] : null
  readonly property string statusPrincipal: principal ? principal.status : (dados ? "cinza" : "carregando")
  readonly property var atual: dados && dados.ufs ? dados.ufs[ufAtual] : null
  readonly property string statusAtual: atual ? atual.status : (dados ? "cinza" : "carregando")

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
    return "SEFAZ " + nomes[ufPrincipal] + ": " + principal.rotulo + "\n" + principal.resumo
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
  onOpenedChanged: if (!opened) ufVista = ""

  function verUf(uf) { ufVista = uf === ufPrincipal ? "" : uf }

  // Grava a UF vista como principal no shell.json; o Omarchy devolve a
  // configuração nova pelo `settings` e a barra troca de bandeira.
  function tornarPrincipal() {
    var uf = ufAtual
    Util.execArgv(["omarchy", "bar", "set", moduleName, "estadoPrincipal", uf])
    ufVista = ""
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
                   "--image", caminhoLocal("bandeiras/" + info.uf.toLowerCase() + ".png"),
                   "SEFAZ " + info.nome + ": " + info.rotulo, info.resumo,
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
    contentWidth: panel.fittedContentWidth(Style.space(400))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight)

    content: PanelKeyCatcher {
      implicitHeight: coluna.implicitHeight
      anchors.fill: parent
      onCloseRequested: root.vendoOutra ? root.verUf(root.ufPrincipal) : root.close()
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

          // Cabeçalho: bandeira e situação da UF vista + ações.
          Item {
            width: parent.width
            height: Math.max(cabecalho.implicitHeight, bandeiraGrande.height, acoes.implicitHeight)

            Bandeira {
              id: bandeiraGrande
              anchors.left: parent.left
              anchors.verticalCenter: parent.verticalCenter
              source: root.bandeira(root.ufAtual)
              altura: Style.space(28)
              foreground: root.foreground
            }
            Column {
              id: cabecalho
              anchors.left: bandeiraGrande.right
              anchors.leftMargin: Style.space(12)
              anchors.right: acoes.left
              anchors.rightMargin: Style.space(8)
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(2)
              Row {
                width: parent.width
                spacing: Style.space(6)
                Text {
                  id: glifoTitulo
                  textFormat: Text.PlainText
                  text: root.marca(root.statusAtual)
                  color: root.corStatus(root.statusAtual, root.foreground)
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.title
                }
                Text {
                  width: parent.width - glifoTitulo.width - parent.spacing
                  textFormat: Text.PlainText
                  text: root.nomes[root.ufAtual] + (root.atual ? " · " + root.atual.rotulo : "")
                  color: root.foreground
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.title
                  font.bold: true
                  elide: Text.ElideRight
                }
              }
              Text {
                width: parent.width
                textFormat: Text.PlainText
                text: root.atual ? root.atual.resumo : (root.erro !== "" ? root.erro : "Consultando o portal…")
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
                visible: root.vendoOutra
                iconText: "󰓎"  // nf-md-star
                tooltipText: "Tornar estado principal"
                foreground: root.foreground
                fontFamily: root.fontFamily
                onClicked: root.tornarPrincipal()
              }
              PanelActionButton {
                visible: root.vendoOutra
                iconText: "󰁍"  // nf-md-arrow_left
                tooltipText: "Voltar ao estado principal"
                foreground: root.foreground
                fontFamily: root.fontFamily
                onClicked: root.verUf(root.ufPrincipal)
              }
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

          PanelSeparator { width: parent.width; foreground: root.foreground; visible: root.atual !== null }
          PanelSectionHeader {
            visible: root.atual !== null
            text: root.atual ? "SERVIÇOS · AUTORIZADOR " + root.atual.autorizador : ""
            foreground: root.foreground
            fontFamily: root.fontFamily
          }
          Column {
            width: parent.width
            visible: root.atual !== null
            Repeater {
              model: root.atual ? root.atual.servicos : []
              delegate: LinhaStatus {
                required property var modelData
                readonly property string status: root.statusServico(modelData.estado)
                titulo: modelData.nome
                estado: root.textoServico(modelData.estado)
                glifo: root.marca(status)
                cor: root.corStatus(status, root.foreground)
                foreground: root.foreground
                dim: root.dim
                fontFamily: root.fontFamily
              }
            }
          }

          // UFs acompanhadas (além da principal), com o resumo de cada uma.
          PanelSeparator { width: parent.width; foreground: root.foreground; visible: root.dados !== null && root.acompanhados.length > 1 }
          PanelSectionHeader {
            visible: root.dados !== null && root.acompanhados.length > 1
            text: "ACOMPANHADOS"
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
                readonly property string status: info ? info.status : "cinza"
                titulo: root.nomes[modelData]
                subtitulo: info ? info.resumo : ""
                estado: info ? info.rotulo : "—"
                bandeira: root.bandeira(modelData)
                selecionada: modelData === root.ufAtual
                glifo: root.marca(status)
                cor: root.corStatus(status, root.foreground)
                foreground: root.foreground
                dim: root.dim
                fontFamily: root.fontFamily
                onClicado: root.verUf(modelData)
              }
            }
          }

          // Todos os estados: clique em um para ver os serviços dele.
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
            columns: 4
            rowSpacing: Style.space(2)
            Repeater {
              model: root.dados && root.dados.ufs ? root.ufsPorNome : []
              delegate: Rectangle {
                id: celula
                required property var modelData
                readonly property var info: root.dados.ufs[modelData] || null
                readonly property string status: info ? info.status : "cinza"
                readonly property color cor: root.corStatus(status, root.foreground)
                readonly property bool selecionada: modelData === root.ufAtual
                width: grade.width / grade.columns
                height: conteudoCelula.implicitHeight + Style.space(8)
                color: selecionada ? Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.14)
                     : (toque.hovered ? Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.07) : "transparent")

                Row {
                  id: conteudoCelula
                  anchors.verticalCenter: parent.verticalCenter
                  x: Style.space(4)
                  spacing: Style.space(6)
                  Bandeira {
                    anchors.verticalCenter: parent.verticalCenter
                    source: root.bandeira(celula.modelData)
                    altura: Style.space(14)
                    foreground: root.foreground
                  }
                  Text {
                    anchors.verticalCenter: parent.verticalCenter
                    textFormat: Text.PlainText
                    text: root.marca(celula.status)
                    color: celula.cor
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.body
                  }
                  Text {
                    anchors.verticalCenter: parent.verticalCenter
                    textFormat: Text.PlainText
                    text: root.rotuloCurto(celula.info)
                    color: celula.status === "verde" ? root.dim : celula.cor
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                  }
                }
                HoverHandler { id: toque; cursorShape: Qt.PointingHandCursor }
                TapHandler { onTapped: root.verUf(celula.modelData) }
              }
            }
          }

          PanelSeparator { width: parent.width; foreground: root.foreground; visible: root.atual !== null }
          PanelSectionHeader {
            visible: root.atual !== null
            text: "CONTINGÊNCIA"
            foreground: root.foreground
            fontFamily: root.fontFamily
          }
          Column {
            width: parent.width
            visible: root.atual !== null
            Repeater {
              model: root.dados && root.dados.autorizadores ? ["SVC-AN", "SVC-RS"] : []
              delegate: LinhaStatus {
                required property var modelData
                readonly property string resumo: root.dados.autorizadores[modelData] || "--"
                readonly property string status: root.statusResumo(resumo)
                titulo: modelData + (root.atual && root.atual.contingencia === modelData ? "  (contingência de " + root.nomes[root.ufAtual] + ")" : "")
                estado: resumo === "--" ? "Sem dados" : resumo
                glifo: root.marca(status)
                cor: root.corStatus(status, root.foreground)
                foreground: root.foreground
                dim: root.dim
                fontFamily: root.fontFamily
              }
            }
          }

          Text {
            width: parent.width
            textFormat: Text.PlainText
            text: root.vendoOutra ? "Esc volta ao estado principal" : "Clique num estado para ver os serviços dele"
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
