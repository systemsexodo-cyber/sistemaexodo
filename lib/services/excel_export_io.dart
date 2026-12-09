import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Salva o arquivo Excel gerado no aparelho e devolve o caminho do arquivo.
///
/// No computador vai para a pasta Downloads do usuário, dentro de
/// `Inventario_Estoque`. No celular, `getDownloadsDirectory` pode não existir:
/// aí usa os documentos do app.
Future<String?> salvarArquivoExcel(List<int> bytes, String nomeArquivo) async {
  Directory destino;
  try {
    destino = await getDownloadsDirectory() ?? Directory.current;
  } catch (_) {
    try {
      destino = await getApplicationDocumentsDirectory();
    } catch (_) {
      destino = Directory.current;
    }
  }

  final pasta = Directory(
    '${destino.path}${Platform.pathSeparator}Inventario_Estoque',
  );
  if (!pasta.existsSync()) pasta.createSync(recursive: true);

  final arquivo = File('${pasta.path}${Platform.pathSeparator}$nomeArquivo');
  await arquivo.writeAsBytes(bytes, flush: true);
  return arquivo.path;
}
