"""Ejecuta la validación y conserva la salida UTF-8 fuera de los repositorios."""
import argparse
import os
from pathlib import Path
import subprocess
import sys

root = Path(__file__).resolve().parents[2]
temporary = (root.parent / '_local' / 'temporary').resolve()
parser = argparse.ArgumentParser()
parser.add_argument('--output', required=True, help='Nombre de archivo nuevo dentro de _local/temporary')
args = parser.parse_args()
if Path(args.output).name != args.output or args.output in ('.', '..'):
    raise SystemExit('El destino debe ser un nombre de archivo, sin directorios.')
temporary.mkdir(parents=True, exist_ok=True)
output = temporary / args.output
if output.exists():
    raise SystemExit('El archivo de salida ya existe; elija otro nombre.')
env = os.environ.copy()
env['PYTHONUTF8'] = '1'
result = subprocess.run([sys.executable, 'scripts/validation/ejecutar_validacion_local.py'],
                        cwd=root, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
with output.open('x', encoding='utf8', newline='\n') as stream:
    stream.write(result.stdout.decode('utf8', errors='strict'))
print('Registro UTF-8 guardado en', output)
print('\n'.join(result.stdout.decode('utf8').splitlines()[-15:]))
sys.exit(result.returncode)
