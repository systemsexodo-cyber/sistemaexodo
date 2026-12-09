import '../pages/html_helper_web.dart';

/// No navegador o arquivo é entregue pelo download do próprio browser.
Future<String?> salvarArquivoExcel(List<int> bytes, String nomeArquivo) async {
  downloadBytes(
    bytes,
    nomeArquivo,
    'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  );
  return nomeArquivo;
}
