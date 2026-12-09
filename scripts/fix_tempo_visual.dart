import 'dart:io';

void main() {
  final p = 'lib/pages/cozinha_mesas_funcionario_page.dart';
  final t = await File(p).readAsString();
  
  // Remove o tempo visível da linha de itens: 'X it. · há Xmin'
  // Substituir por apenas a quantidade de itens
  final oldText = "'. it. · $tempoAberto'";
  final newText = "'. it.'";
  
  final count = t.split(oldText).length - 1;
  if (count == 0) {
    print('Nenhuma alteracao encontrada');
    return;
  }
  
  final newT = t.replaceAll(oldText, newText);
  await File(p).writeAsString(newT);
  print('OK: Tempo removido de $count ocorrencias');
}
