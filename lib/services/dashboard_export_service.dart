import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../pages/html_helper_stub.dart'
    if (dart.library.html) '../pages/html_helper_web.dart' as html_helper;

/// Um bloco do Dashboard: um cabeçalho de colunas e as linhas já formatadas.
class DashSecao {
  const DashSecao(this.titulo, this.colunas, this.linhas);

  final String titulo;
  final List<String> colunas;
  final List<List<String>> linhas;
}

/// Um card do Dashboard pronto para exportar (CSV ou PDF).
class DashRelatorio {
  const DashRelatorio({
    required this.titulo,
    this.subtitulo = '',
    required this.secoes,
  });

  final String titulo;
  final String subtitulo;
  final List<DashSecao> secoes;
}

/// Exportação dos cards do Dashboard.
///
/// Cada card monta o seu [DashRelatorio] com os mesmos números que mostra na
/// tela; daqui sai o arquivo nos dois formatos (CSV para Excel, PDF para
/// imprimir/compartilhar). Nada é recalculado aqui de propósito: os valores
/// vêm formatados do card, então o arquivo nunca difere do que está na tela.
class DashboardExportService {
  static String _limpar(String? texto) => (texto ?? '')
      .replaceAll('\r', ' ')
      .replaceAll('\n', ' ')
      .replaceAll(';', ',')
      .trim();

  /// Nome de arquivo seguro a partir do título do card.
  static String _nomeBase(String titulo) {
    final limpo = titulo
        .toLowerCase()
        .replaceAll(RegExp(r'[áàâãä]'), 'a')
        .replaceAll(RegExp(r'[éèêë]'), 'e')
        .replaceAll(RegExp(r'[íìîï]'), 'i')
        .replaceAll(RegExp(r'[óòôõö]'), 'o')
        .replaceAll(RegExp(r'[úùûü]'), 'u')
        .replaceAll('ç', 'c')
        .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
        .replaceAll(RegExp(r'_+'), '_')
        .replaceAll(RegExp(r'^_|_$'), '');
    final base = limpo.isEmpty ? 'dashboard' : limpo;
    return '${base}_${DateFormat('yyyy_MM_dd').format(DateTime.now())}';
  }

  static String _cabecalho(DashRelatorio relatorio) {
    final df = DateFormat('dd/MM/yyyy HH:mm');
    final buffer = StringBuffer();
    buffer.writeln(_limpar(relatorio.titulo).toUpperCase());
    if (relatorio.subtitulo.trim().isNotEmpty) {
      buffer.writeln('Periodo;${_limpar(relatorio.subtitulo)}');
    }
    buffer.writeln('Emitido em;${df.format(DateTime.now())}');
    return buffer.toString();
  }

  /// CSV com ponto e vírgula (abre direto no Excel em português).
  /// Devolve false quando o usuário cancela o diálogo de salvar.
  static Future<bool> exportarCsv(DashRelatorio relatorio) async {
    final buffer = StringBuffer()..write(_cabecalho(relatorio));
    for (final secao in relatorio.secoes) {
      buffer.writeln();
      buffer.writeln(_limpar(secao.titulo).toUpperCase());
      buffer.writeln(secao.colunas.map(_limpar).join(';'));
      for (final linha in secao.linhas) {
        buffer.writeln(linha.map(_limpar).join(';'));
      }
    }

    final nomeArquivo = '${_nomeBase(relatorio.titulo)}.csv';
    final bytes = Uint8List.fromList(utf8.encode(buffer.toString()));
    if (kIsWeb) {
      html_helper.downloadBytes(bytes, nomeArquivo, 'text/csv;charset=utf-8');
      return true;
    }
    final caminho = await FilePicker.platform.saveFile(
      dialogTitle: 'Salvar ${relatorio.titulo} em CSV',
      fileName: nomeArquivo,
      type: FileType.custom,
      allowedExtensions: ['csv'],
      bytes: bytes,
    );
    return caminho != null;
  }

  /// PDF A4 com uma tabela por seção (cabeçalho repete em cada página).
  static Future<void> exportarPdf(DashRelatorio relatorio) async {
    final doc = pw.Document();
    final df = DateFormat('dd/MM/yyyy HH:mm');

    pw.Widget tabela(DashSecao secao) {
      if (secao.linhas.isEmpty) {
        return pw.Padding(
          padding: const pw.EdgeInsets.only(top: 2, bottom: 4),
          child: pw.Text('Nenhum registro no período.',
              style: const pw.TextStyle(fontSize: 9)),
        );
      }
      return pw.TableHelper.fromTextArray(
        headers: secao.colunas,
        data: secao.linhas,
        border: pw.TableBorder.all(color: PdfColors.grey500, width: 0.4),
        headerDecoration: const pw.BoxDecoration(color: PdfColors.grey300),
        headerStyle:
            pw.TextStyle(fontSize: 8, fontWeight: pw.FontWeight.bold),
        cellStyle: const pw.TextStyle(fontSize: 8),
        cellPadding: const pw.EdgeInsets.all(3),
        headerPadding: const pw.EdgeInsets.all(3),
        cellAlignments: {
          for (var i = 0; i < secao.colunas.length; i++) i: pw.Alignment.centerLeft,
        },
      );
    }

    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(28),
        header: (context) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Text(
              relatorio.titulo.toUpperCase(),
              style: pw.TextStyle(fontSize: 14, fontWeight: pw.FontWeight.bold),
            ),
            pw.SizedBox(height: 2),
            pw.Text(
              [
                if (relatorio.subtitulo.trim().isNotEmpty) relatorio.subtitulo,
                'Emitido em ${df.format(DateTime.now())}',
              ].join('  •  '),
              style: const pw.TextStyle(fontSize: 9),
            ),
            pw.Divider(thickness: 1),
          ],
        ),
        footer: (context) => pw.Align(
          alignment: pw.Alignment.centerRight,
          child: pw.Text(
            'Página ${context.pageNumber} de ${context.pagesCount}',
            style: const pw.TextStyle(fontSize: 8),
          ),
        ),
        build: (context) => [
          for (final secao in relatorio.secoes) ...[
            pw.Padding(
              padding: const pw.EdgeInsets.only(top: 12, bottom: 5),
              child: pw.Text(
                secao.titulo.toUpperCase(),
                style:
                    pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold),
              ),
            ),
            tabela(secao),
          ],
        ],
      ),
    );

    await Printing.sharePdf(
      bytes: await doc.save(),
      filename: '${_nomeBase(relatorio.titulo)}.pdf',
    );
  }
}
