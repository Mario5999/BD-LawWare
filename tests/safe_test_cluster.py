"""Rechaza pruebas con escritura fuera del clúster local aislado del proyecto."""
from pathlib import Path
import os
import subprocess


def require_disposable_cluster(psql):
    if (os.environ.get('PGHOST') != '127.0.0.1' or os.environ.get('PGPORT') != '55439'
            or not os.environ.get('PGDATABASE', '').startswith('lawware_test_')):
        raise SystemExit('Las pruebas solo aceptan una BD lawware_test_* en 127.0.0.1:55439.')
    if (os.environ.get('PGHOSTADDR') not in (None, '', '127.0.0.1')
            or any(os.environ.get(key) for key in ('PGSERVICE', 'PGSERVICEFILE', 'PGOPTIONS'))):
        raise SystemExit('Retire PGHOSTADDR no local, PGSERVICE, PGSERVICEFILE y PGOPTIONS antes de probar.')
    env = os.environ.copy()
    env.update(PGUSER='postgres', PGDATABASE='postgres')
    result = subprocess.run([psql, '-X', '-At', '-v', 'ON_ERROR_STOP=1', '-c', 'SHOW data_directory'],
                            text=True, encoding='utf8', capture_output=True, env=env)
    expected = Path(__file__).resolve().parents[2] / '_local' / 'temporary' / 'pg-local'
    if result.returncode or os.path.normcase(os.path.realpath(result.stdout.strip())) != os.path.normcase(os.path.realpath(expected)):
        raise SystemExit('El servidor no coincide con el clúster aislado del proyecto.')
