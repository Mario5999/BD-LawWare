"""Compara DBML con catálogo; informa semántica que DBML no representa."""
import shutil
from collections import Counter
from pathlib import Path
import json
import os
import re
import subprocess
import sys

root = Path(__file__).resolve().parents[2]
psql = os.environ.get('PSQL') or shutil.which('psql') or (r'C:\Program Files\PostgreSQL\17\bin\psql.exe' if os.name == 'nt' else 'psql')


def query(sql):
    r = subprocess.run([psql, '-X', '-At', '-v', 'ON_ERROR_STOP=1', '-c', sql],
                       text=True, capture_output=True, encoding='utf8')
    if r.returncode:
        raise RuntimeError(r.stderr)
    return json.loads(r.stdout)


raw = (root / 'diagrams/modelo_dbdiagram_v2_2.dbml').read_text(encoding='utf8')
declared_null = {}
declared_pk = set()
declared_unique = set()
for match in re.finditer(r'(?m)^Table\s+(\w+)\s*\{', raw):
    table = match.group(1)
    i = match.end()
    j = i
    depth = 1
    while depth and j < len(raw):
        depth += (raw[j] == '{') - (raw[j] == '}')
        j += 1
    block = raw[i:j - 1]
    for line in block.splitlines():
        column = re.match(r'^  (\w+)\s+(?:uuid|varchar(?:\(\d+\))?|char(?:\(\d+\))?|text|smallint|integer|int|boolean|timestamptz|inet|jsonb|numeric(?:\([^)]*\))?)(?:\s+\[(.*)\])?\s*$', line)
        if column:
            name, opts = column.groups()
            opts = opts or ''
            is_pk = bool(re.search(r'\bpk\b', opts))
            declared_null[(table, name)] = bool(re.search(r'\bnot null\b', opts)) or is_pk
            if is_pk:
                declared_pk.add((table, (name,)))
                declared_unique.add((table, (name,)))
            if re.search(r'\bunique\b', opts):
                declared_unique.add((table, (name,)))
        index = re.match(r'^\s+\(([^)]+)\)\s*\[(pk|unique)\]\s*$', line)
        if index:
            cols = tuple(x.strip() for x in index.group(1).split(','))
            declared_unique.add((table, cols))
            if index.group(2) == 'pk':
                declared_pk.add((table, cols))

columns = query("""SELECT coalesce(json_agg(json_build_array(c.relname,a.attname,a.attnotnull,pg_get_expr(d.adbin,d.adrelid))),'[]')
 FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace JOIN pg_attribute a ON a.attrelid=c.oid AND a.attnum>0 AND NOT a.attisdropped
 LEFT JOIN pg_attrdef d ON d.adrelid=c.oid AND d.adnum=a.attnum WHERE n.nspname='lawware' AND c.relkind='r'""")
indexes = query("""SELECT coalesce(json_agg(json_build_object('tabla',c.relname,'nombre',ic.relname,'primary',i.indisprimary,'unique',i.indisunique,
 'columns',ARRAY(SELECT a.attname FROM unnest(i.indkey) WITH ORDINALITY x(n,pos) JOIN pg_attribute a ON a.attrelid=c.oid AND a.attnum=x.n WHERE x.pos<=i.indnkeyatts ORDER BY x.pos),
 'predicate',pg_get_expr(i.indpred,i.indrelid),'expression',pg_get_expr(i.indexprs,i.indrelid),'definition',pg_get_indexdef(i.indexrelid)) ORDER BY c.relname,ic.relname),'[]')
 FROM pg_index i JOIN pg_class c ON c.oid=i.indrelid JOIN pg_class ic ON ic.oid=i.indexrelid JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='lawware'""")
constraints = query("""SELECT coalesce(json_agg(json_build_object('tabla',c.relname,'nombre',k.conname,'tipo',k.contype,
 'definicion',pg_get_constraintdef(k.oid),'validada',k.convalidated,'delete',k.confdeltype,'update',k.confupdtype)
 ORDER BY c.relname,k.conname),'[]') FROM pg_constraint k JOIN pg_class c ON c.oid=k.conrelid JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='lawware'""")

actual_null = {(t, c): nn for t, c, nn, default in columns}
actual_pk = {(i['tabla'], tuple(i['columns'])) for i in indexes if i['primary']}
actual_unique = {(i['tabla'], tuple(i['columns'])) for i in indexes
                 if i['unique'] and i['predicate'] is None and i['expression'] is None}
differences = []
for key in sorted(set(declared_null) | set(actual_null)):
    if declared_null.get(key) != actual_null.get(key):
        differences.append(f'nulabilidad {key}: DBML={declared_null.get(key)}, SQL={actual_null.get(key)}')
for label, expected, actual in [('PK', declared_pk, actual_pk), ('unique simple/compuesta', declared_unique, actual_unique)]:
    for item in sorted(expected - actual):
        differences.append(f'{label} solo DBML: {item}')
    for item in sorted(actual - expected):
        differences.append(f'{label} solo SQL: {item}')

checks = [c for c in constraints if c['tipo'] == 'c']
foreign = [c for c in constraints if c['tipo'] == 'f']
for item in constraints:
    if not item['validada']:
        differences.append(f"restriccion no validada: {item['tabla']}.{item['nombre']}")
unrepresented = [i for i in indexes if not i['primary'] and
                 (not i['unique'] or i['predicate'] is not None or i['expression'] is not None)]
result = {
    'columnas_nulabilidad': len(columns), 'pk_sql': len(actual_pk), 'pk_dbml': len(declared_pk),
    'indices_unicos_no_parciales_sql': len(actual_unique), 'indices_unicos_dbml': len(declared_unique),
    'indices_totales_sql': len(indexes), 'indices_no_expresados_en_dbml': unrepresented,
    'checks_sql_no_expresados_en_dbml': checks,
    'defaults_sql_no_expresados_en_dbml': [{'tabla': t, 'columna': c, 'default': d} for t, c, nn, d in columns if d is not None],
    'fk_acciones_no_expresadas_en_dbml': [{'tabla': c['tabla'], 'nombre': c['nombre'], 'definicion': c['definicion']} for c in foreign],
    'conteos_constraints_sql': dict(Counter(c['tipo'] for c in constraints)),
    'diferencias_semantica_declarada': differences,
}
print(json.dumps(result, ensure_ascii=False, indent=2))
sys.exit(bool(differences))
