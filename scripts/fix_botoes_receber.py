"""Botoes de receber sempre visiveis (sem arrastar para baixo).

Nos dialogos de Mesa e Comanda o botao verde "Escolher Forma de Pagamento"
ficava no FIM do conteudo que rola: com a lista de itens grande, o garcom tinha
de arrastar a tela para dentro do dialogo para achar o botao. Agora a acao
principal vai para `actions` (rodape fixo do dialogo), que nunca sai da tela.
"""
import io
import sys


def read(path):
    with io.open(path, "r", encoding="utf-8", newline="") as f:
        return f.read()


def write(path, text):
    with io.open(path, "w", encoding="utf-8", newline="") as f:
        f.write(text)


def nl_of(text):
    return "\r\n" if "\r\n" in text else "\n"


def replace_all(text, old, new, label, minimo=2):
    old = old.replace("\n", nl_of(text))
    new = new.replace("\n", nl_of(text))
    achados = text.count(old)
    if achados < minimo:
        sys.exit(
            "ERRO [%s]: esperava ao menos %d ocorrencias, achei %d"
            % (label, minimo, achados)
        )
    return text.replace(old, new)


def replace_once(text, old, new, label):
    old = old.replace("\n", nl_of(text))
    new = new.replace("\n", nl_of(text))
    if text.count(old) != 1:
        sys.exit("ERRO [%s]: esperava 1 ocorrencia, achei %d" % (label, text.count(old)))
    return text.replace(old, new)


p = "lib/pages/cozinha_mesas_funcionario_page.dart"
t = read(p)

# 1) Tira o botao grande de dentro do conteudo que rola (mesa e comanda).
t = replace_all(
    t,
    """                      const SizedBox(height: 12),
                      ElevatedButton(
                        onPressed: confirmarRecebimento,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.green,
                          minimumSize: const Size(double.infinity, 48),
                        ),
                        child: const Text('Escolher Forma de Pagamento'),
                      ),
""",
    """                      const SizedBox(height: 8),
                      Text(
                        'Toque em RECEBER no rodape para escolher a forma de pagamento.',
                        style: TextStyle(color: Colors.white54, fontSize: 11),
                      ),
""",
    "botoes dentro do scroll",
)

# 2) Mesa: acao principal no rodape fixo do dialogo.
t = replace_once(
    t,
    """        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
                child: const Text('Cancelar', style: TextStyle(color: Colors.grey)),
              ),
""",
    """        actions: [
          ElevatedButton.icon(
            onPressed: confirmarRecebimento,
            icon: const Icon(Icons.payment, size: 18),
            label: const Text('RECEBER'),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.green,
              foregroundColor: Colors.white,
              minimumSize: const Size(130, 44),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context),
                child: const Text('Cancelar', style: TextStyle(color: Colors.grey)),
              ),
""",
    "acoes da mesa",
)

# 3) Comanda: o botao do rodape aparecia so com item marcado (no modo "valor
#    livre" ficava escondido). Agora aparece sempre.
t = replace_once(
    t,
    """              if (quantidadesSelecionadas.isNotEmpty || quantidadePessoasCouvertSelecionada > 0)
                ElevatedButton(
                  onPressed: confirmarRecebimento,
                  style: ElevatedButton.styleFrom(backgroundColor: Colors.green),
                  child: const Text('Continuar'),
                ),
""",
    """              ElevatedButton.icon(
                onPressed: confirmarRecebimento,
                icon: const Icon(Icons.payment, size: 18),
                label: const Text('RECEBER'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.green,
                  foregroundColor: Colors.white,
                  minimumSize: const Size(130, 44),
                ),
              ),
""",
    "acoes da comanda",
)

write(p, t)
print("OK: botoes de receber fixados no rodape")
