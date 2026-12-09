import io
import sys

p = 'lib/pages/cozinha_mesas_funcionario_page.dart'
with io.open(p, 'r', encoding='utf-8', newline='') as f:
    t = f.read()

old = "'${_contarItensMesa(item, dataService)} it. · $tempoAberto'"
new = "'${_contarItensMesa(item, dataService)} it.'"
count = t.count(old)
if count == 0:
    print('NOT FOUND')
    sys.exit(1)
t = t.replace(old, new)
with io.open(p, 'w', encoding='utf-8', newline='') as f:
    f.write(t)
print('OK: %d' % count)
