import 'dart:typed_data';

import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../models/empresa.dart';
import '../models/nfse.dart';
import '../models/servico_realizado.dart';

/// Gera o PDF da Nota Fiscal de Serviço Eletrônica (DANFSE).
///
/// O documento nasce dos dados já gravados em [Nfse] (que mora dentro da
/// linha do serviço) e do emitente cadastro na [Empresa] - não depende de
/// rede, então funciona também com a nota emitida em outra máquina.
class NfsePdfService {
  static final NumberFormat _moeda = NumberFormat.currency(
    locale: 'pt_BR',
    symbol: 'R\$',
  );
  static final DateFormat _dataHora = DateFormat('dd/MM/yyyy HH:mm');
  static final DateFormat _data = DateFormat('dd/MM/yyyy');

  static Future<Uint8List> gerarPdf({
    required Nfse nfse,
    ServicoRealizado? servico,
    Empresa? empresa,
  }) async {
    final documento = pw.Document();
    final agora = DateTime.now();

    documento.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(32),
        header: (context) => _cabecalho(nfse, empresa),
        footer: (context) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.stretch,
          children: [
            pw.Divider(color: PdfColors.grey400),
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Text(
                  'Sistema Éxodo - Gestão Inteligente',
                  style: const pw.TextStyle(
                    fontSize: 8,
                    color: PdfColors.grey700,
                  ),
                ),
                pw.Text(
                  'Gerado em ${_dataHora.format(agora)}',
                  style: const pw.TextStyle(
                    fontSize: 8,
                    color: PdfColors.grey700,
                  ),
                ),
              ],
            ),
          ],
        ),
        build: (context) => [
          _identificacao(nfse),
          pw.SizedBox(height: 12),
          _emitente(empresa),
          pw.SizedBox(height: 12),
          _tomador(nfse),
          pw.SizedBox(height: 12),
          _servico(nfse, servico),
          pw.SizedBox(height: 12),
          _valores(nfse),
          pw.SizedBox(height: 14),
          _rodapeLegal(nfse),
        ],
      ),
    );

    return documento.save();
  }

  /// Abre a janela de impressão do sistema com o DANFSE.
  static Future<void> imprimir({
    required Nfse nfse,
    ServicoRealizado? servico,
    Empresa? empresa,
  }) async {
    final bytes = await gerarPdf(nfse: nfse, servico: servico, empresa: empresa);
    await Printing.layoutPdf(
      onLayout: (format) async => bytes,
      name: 'nfse_${_arquivoSeguro(nfse)}',
    );
  }

  /// Compartilha o PDF (WhatsApp, e-mail, salvar em arquivo...).
  static Future<void> compartilhar({
    required Nfse nfse,
    ServicoRealizado? servico,
    Empresa? empresa,
  }) async {
    final bytes = await gerarPdf(nfse: nfse, servico: servico, empresa: empresa);
    await Printing.sharePdf(
      bytes: bytes,
      filename: 'nfse_${_arquivoSeguro(nfse)}.pdf',
    );
  }

  /// Texto curto para colar na conversa do cliente (mesmo uso do WhatsApp).
  static String textoParaCompartilhar(Nfse nfse) {
    final buffer = StringBuffer()
      ..writeln('*NFS-e ${nfse.numeroNfse ?? 'em emissão'}*')
      ..writeln('Serviço: ${nfse.numeroServico}')
      ..writeln('Tomador: ${nfse.nomeTomador}')
      ..writeln('Data: ${_data.format(nfse.dataEmissao)}')
      ..writeln('Situação: ${_situacaoTexto(nfse)}')
      ..writeln()
      ..writeln('Serviço: ${_moeda.format(nfse.valorServicos)}')
      ..writeln(
        'ISS (${nfse.aliquotaIss.toStringAsFixed(2)}%): ${_moeda.format(nfse.valorIss)}',
      )
      ..writeln('*Total: ${_moeda.format(nfse.valorTotal)}*');
    if ((nfse.chaveAcesso ?? '').isNotEmpty) {
      buffer.writeln('Chave de acesso: ${nfse.chaveAcesso}');
    }
    return buffer.toString();
  }

  static String _arquivoSeguro(Nfse nfse) {
    final identificador = nfse.numeroNfse ?? nfse.numeroServico;
    return identificador.replaceAll(RegExp(r'[^0-9A-Za-z_-]'), '_');
  }

  static String _situacaoTexto(Nfse nfse) {
    switch (nfse.status) {
      case NfseStatus.rascunho:
        return 'RASCUNHO (não emitida)';
      case NfseStatus.enviado:
        return 'ENVIADA - aguardando autorização';
      case NfseStatus.autorizado:
        return 'AUTORIZADA';
      case NfseStatus.cancelado:
        return 'CANCELADA';
      case NfseStatus.rejeitado:
        return 'REJEITADA';
      case NfseStatus.erro:
        return 'ERRO';
    }
  }

  // ==================== Blocos do PDF ====================

  static pw.Widget _cabecalho(Nfse nfse, Empresa? empresa) {
    final nomeEmitente = (empresa?.nomeExibicao ?? '').trim();
    final autorizada = nfse.status == NfseStatus.autorizado;

    return pw.Container(
      margin: const pw.EdgeInsets.only(bottom: 14),
      padding: const pw.EdgeInsets.all(12),
      decoration: pw.BoxDecoration(
        color: autorizada ? PdfColors.blueGrey900 : PdfColors.grey800,
        borderRadius: pw.BorderRadius.circular(6),
      ),
      child: pw.Row(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Expanded(
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Text(
                  'NOTA FISCAL DE SERVIÇO ELETRÔNICA',
                  style: pw.TextStyle(
                    color: PdfColors.white,
                    fontSize: 15,
                    fontWeight: pw.FontWeight.bold,
                  ),
                ),
                if (nomeEmitente.isNotEmpty) ...[
                  pw.SizedBox(height: 3),
                  pw.Text(
                    nomeEmitente,
                    style: const pw.TextStyle(
                      color: PdfColors.white,
                      fontSize: 10,
                    ),
                  ),
                ],
                if ((empresa?.cnpj ?? '').trim().isNotEmpty)
                  pw.Text(
                    'CNPJ: ${empresa!.cnpj}',
                    style: const pw.TextStyle(
                      color: PdfColors.grey300,
                      fontSize: 8,
                    ),
                  ),
              ],
            ),
          ),
          pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.end,
            children: [
              pw.Text(
                nfse.numeroNfse ?? 'SEM NÚMERO',
                style: pw.TextStyle(
                  color: PdfColors.white,
                  fontSize: 16,
                  fontWeight: pw.FontWeight.bold,
                ),
              ),
              pw.SizedBox(height: 3),
              pw.Text(
                _situacaoTexto(nfse),
                style: const pw.TextStyle(
                  color: PdfColors.grey300,
                  fontSize: 8,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  static pw.Widget _identificacao(Nfse nfse) {
    return _caixa(
      'IDENTIFICAÇÃO DA NFS-e',
      [
        _duasColunas('Número', nfse.numeroNfse ?? '-'),
        _duasColunas('Série', nfse.serie ?? '-'),
        _duasColunas('Data de emissão', _data.format(nfse.dataEmissao)),
        _duasColunas(
          'Data de autorização',
          nfse.dataAutorizacao == null ? '-' : _data.format(nfse.dataAutorizacao!),
        ),
        _duasColunas('Situação', _situacaoTexto(nfse)),
        _duasColunas('Protocolo', nfse.protocolo ?? '-'),
        _linhaChave('Chave de acesso', nfse.chaveAcesso ?? '-'),
        if ((nfse.observacao ?? '').trim().isNotEmpty)
          _linhaChave('Observação', nfse.observacao!.trim()),
      ],
    );
  }

  static pw.Widget _emitente(Empresa? empresa) {
    if (empresa == null) return pw.SizedBox.shrink();

    final endereco = [
      (empresa.endereco ?? '').trim(),
      (empresa.numero ?? '').trim(),
      (empresa.complemento ?? '').trim(),
    ].where((p) => p.isNotEmpty).join(', ');
    final municipio = [
      (empresa.cidade ?? '').trim(),
      (empresa.estado ?? '').trim(),
    ].where((p) => p.isNotEmpty).join(' - ');

    return _caixa(
      'EMITENTE',
      [
        _duasColunas('Razão social', empresa.razaoSocial),
        if ((empresa.nomeFantasia ?? '').trim().isNotEmpty)
          _duasColunas('Nome fantasia', empresa.nomeFantasia!.trim()),
        _duasColunas('CNPJ', empresa.cnpj ?? '-'),
        _duasColunas('Inscrição municipal', empresa.inscricaoMunicipal ?? '-'),
        if (endereco.isNotEmpty) _duasColunas('Endereço', endereco),
        if (municipio.isNotEmpty) _duasColunas('Município/UF', municipio),
        if ((empresa.cep ?? '').trim().isNotEmpty)
          _duasColunas('CEP', empresa.cep!.trim()),
      ],
    );
  }

  static pw.Widget _tomador(Nfse nfse) {
    return _caixa(
      'TOMADOR DO SERVIÇO',
      [
        _duasColunas('Nome', nfse.nomeTomador),
        _duasColunas('CPF/CNPJ', nfse.cpfCnpjTomador),
      ],
    );
  }

  static pw.Widget _servico(Nfse nfse, ServicoRealizado? servico) {
    final itens = servico?.servicos ?? const [];

    return _caixa(
      'SERVIÇO PRESTADO',
      [
        _duasColunas('Código (NBS)', nfse.codigoServico),
        pw.Padding(
          padding: const pw.EdgeInsets.symmetric(vertical: 3),
          child: pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Text(
                'Descrição',
                style: pw.TextStyle(
                  fontSize: 7,
                  fontWeight: pw.FontWeight.bold,
                  color: PdfColors.grey700,
                ),
              ),
              pw.SizedBox(height: 2),
              pw.Text(nfse.descricaoServico, style: const pw.TextStyle(fontSize: 9)),
            ],
          ),
        ),
        if (itens.isNotEmpty) ...[
          pw.Divider(color: PdfColors.grey400),
          pw.SizedBox(height: 4),
          for (final item in itens)
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Expanded(
                  child: pw.Text(
                    item.descricao,
                    style: const pw.TextStyle(fontSize: 8),
                  ),
                ),
                pw.Text(
                  _moeda.format(item.valor + item.valorAdicional),
                  style: const pw.TextStyle(fontSize: 8),
                ),
              ],
            ),
        ],
      ],
    );
  }

  static pw.Widget _valores(Nfse nfse) {
    return _caixa(
      'VALORES',
      [
        _linhaTotal('Valor dos serviços', _moeda.format(nfse.valorServicos)),
        _linhaTotal(
          'ISS (${nfse.aliquotaIss.toStringAsFixed(2)}%)',
          _moeda.format(nfse.valorIss),
        ),
        pw.Divider(color: PdfColors.grey500),
        _linhaTotal(
          'TOTAL DA NFS-e',
          _moeda.format(nfse.valorTotal),
          destaque: true,
        ),
      ],
    );
  }

  static pw.Widget _rodapeLegal(Nfse nfse) {
    final texto = nfse.status == NfseStatus.autorizado
        ? 'NFS-e emitida conforme a legislação municipal do município do '
            'emitente. Documento gerado eletronicamente; conserve esta via '
            'para conferência junto ao tomador do serviço.'
        : 'DOCUMENTO SEM VALOR FISCAL: a nota ainda não foi autorizada pela '
            'prefeitura. Reemita pela tela de Serviços para obter o DANFSE '
            'válido.';

    return pw.Container(
      width: double.infinity,
      padding: const pw.EdgeInsets.all(9),
      decoration: pw.BoxDecoration(
        border: pw.Border.all(
          color: nfse.status == NfseStatus.autorizado
              ? PdfColors.grey400
              : PdfColors.orange,
        ),
        borderRadius: pw.BorderRadius.circular(4),
      ),
      child: pw.Text(
        texto,
        style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700),
      ),
    );
  }

  // ==================== Auxiliares de layout ====================

  static pw.Widget _caixa(String titulo, List<pw.Widget> linhas) {
    return pw.Container(
      width: double.infinity,
      padding: const pw.EdgeInsets.all(10),
      decoration: pw.BoxDecoration(
        border: pw.Border.all(color: PdfColors.grey400),
        borderRadius: pw.BorderRadius.circular(4),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Text(
            titulo,
            style: pw.TextStyle(
              fontSize: 7,
              fontWeight: pw.FontWeight.bold,
              color: PdfColors.grey700,
            ),
          ),
          pw.SizedBox(height: 5),
          ...linhas,
        ],
      ),
    );
  }

  static pw.Widget _duasColunas(String rotulo, String valor) {
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(vertical: 2),
      child: pw.Row(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.SizedBox(
            width: 130,
            child: pw.Text(
              rotulo,
              style: pw.TextStyle(
                fontSize: 8,
                fontWeight: pw.FontWeight.bold,
                color: PdfColors.grey700,
              ),
            ),
          ),
          pw.Expanded(
            child: pw.Text(
              valor.trim().isEmpty ? '-' : valor.trim(),
              style: const pw.TextStyle(fontSize: 9),
            ),
          ),
        ],
      ),
    );
  }

  /// Linha que pode quebrar em várias (chave de acesso costuma ser longa).
  static pw.Widget _linhaChave(String rotulo, String valor) {
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(vertical: 2),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Text(
            rotulo,
            style: pw.TextStyle(
              fontSize: 8,
              fontWeight: pw.FontWeight.bold,
              color: PdfColors.grey700,
            ),
          ),
          pw.Text(valor, style: const pw.TextStyle(fontSize: 8)),
        ],
      ),
    );
  }

  static pw.Widget _linhaTotal(
    String rotulo,
    String valor, {
    bool destaque = false,
  }) {
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(vertical: 1),
      child: pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        children: [
          pw.Text(
            rotulo,
            style: pw.TextStyle(
              fontSize: destaque ? 9 : 8,
              fontWeight: destaque ? pw.FontWeight.bold : pw.FontWeight.normal,
            ),
          ),
          pw.Text(
            valor,
            style: pw.TextStyle(
              fontSize: destaque ? 11 : 8,
              fontWeight: pw.FontWeight.bold,
              color: destaque ? PdfColors.blueGrey900 : PdfColors.black,
            ),
          ),
        ],
      ),
    );
  }
}
