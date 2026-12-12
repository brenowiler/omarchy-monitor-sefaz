import QtQuick

// Bandeira de uma UF, na proporção do arquivo, com um contorno fino para
// as que têm branco na borda não sumirem em temas claros.
Item {
  id: root

  property url source
  property real altura: 14
  property color foreground: "white"

  height: altura
  width: imagem.status === Image.Ready && imagem.implicitHeight > 0
    ? Math.round(altura * imagem.implicitWidth / imagem.implicitHeight)
    : Math.round(altura * 1.5)
  implicitWidth: width
  implicitHeight: height

  Image {
    id: imagem
    anchors.fill: parent
    source: root.source
    fillMode: Image.Stretch
    smooth: true
    mipmap: true
    asynchronous: true
  }
  Rectangle {
    anchors.fill: parent
    color: "transparent"
    border.width: 1
    border.color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.25)
  }
}
