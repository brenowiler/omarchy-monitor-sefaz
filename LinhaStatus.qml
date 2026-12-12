import QtQuick
import qs.Commons

// Uma linha do painel: glifo colorido, título (e subtítulo) e o estado à direita.
Item {
  id: linha

  property string titulo: ""
  property string subtitulo: ""
  property string estado: ""
  property string glifo: ""
  property color cor: foreground
  property color foreground: "white"
  property color dim: Qt.darker(foreground, 1.5)
  property string fontFamily: Style.font.family

  width: parent ? parent.width : 0
  implicitHeight: Math.max(textos.implicitHeight, estadoTexto.implicitHeight) + Style.space(6)

  Text {
    id: icone
    anchors.left: parent.left
    anchors.verticalCenter: parent.verticalCenter
    width: Style.space(22)
    textFormat: Text.PlainText
    text: linha.glifo
    color: linha.cor
    font.family: linha.fontFamily
    font.pixelSize: Style.font.title
  }

  Column {
    id: textos
    anchors.left: icone.right
    anchors.right: estadoTexto.left
    anchors.rightMargin: Style.space(8)
    anchors.verticalCenter: parent.verticalCenter

    Text {
      width: parent.width
      textFormat: Text.PlainText
      text: linha.titulo
      color: linha.foreground
      font.family: linha.fontFamily
      font.pixelSize: Style.font.body
      elide: Text.ElideRight
    }
    Text {
      visible: linha.subtitulo !== ""
      width: parent.width
      textFormat: Text.PlainText
      text: linha.subtitulo
      color: linha.dim
      font.family: linha.fontFamily
      font.pixelSize: Style.font.caption
      elide: Text.ElideRight
    }
  }

  Text {
    id: estadoTexto
    anchors.right: parent.right
    anchors.verticalCenter: parent.verticalCenter
    textFormat: Text.PlainText
    text: linha.estado
    color: linha.cor
    font.family: linha.fontFamily
    font.pixelSize: Style.font.body
  }
}
