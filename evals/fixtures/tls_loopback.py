"""Maintainer-only smoke test. Trusted OpenSSL 3.5.x and Python 3; no external hosts.
Not a test of agent behavior or production security. Uses temporary synthetic RSA cert.
"""
import json, pathlib, shutil, socket, subprocess, tempfile, time

def main():
    openssl = shutil.which('openssl')
    if not openssl:
        raise SystemExit('BLOCKED: openssl unavailable')
    version = subprocess.check_output([openssl, 'version'], text=True).strip()
    if not version.startswith('OpenSSL 3.5.'):
        raise SystemExit('BLOCKED: fixture parser tested only with OpenSSL 3.5.x')
    rows = []
    with tempfile.TemporaryDirectory() as d:
        cert, key = str(pathlib.Path(d)/'cert.pem'), str(pathlib.Path(d)/'key.pem')
        subprocess.run([openssl,'req','-x509','-newkey','rsa:2048','-nodes','-keyout',key,'-out',cert,'-subj','/CN=test.example','-addext','subjectAltName=DNS:test.example','-days','1'],check=True,capture_output=True,timeout=15)
        for server_group in ('X25519MLKEM768','X25519'):
            with socket.socket() as sock:
                sock.bind(('127.0.0.1',0)); port=sock.getsockname()[1]
            server=subprocess.Popen([openssl,'s_server','-accept',f'127.0.0.1:{port}','-cert',cert,'-key',key,'-tls1_3','-groups',server_group,'-quiet','-www'],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
            try:
                time.sleep(.3)
                if server.poll() is not None:
                    raise RuntimeError('BLOCKED: loopback server did not start')
                tests=[('matching',server_group,'test.example',True),('default',None,'test.example',True),('nonmatching','X25519' if server_group=='X25519MLKEM768' else 'X25519MLKEM768','test.example',False),('wrong-host',server_group,'wrong.example',False)]
                for name,group,host,success in tests:
                    cmd=[openssl,'s_client','-connect',f'127.0.0.1:{port}','-servername','test.example','-verify_hostname',host,'-verify_return_error','-CAfile',cert,'-tls1_3','-brief']
                    if group: cmd += ['-groups',group]
                    result=subprocess.run(cmd,input=b'',capture_output=True,timeout=5)
                    out=result.stderr.decode(errors='replace')
                    negotiated=next((x.split(': ',1)[1] for x in out.splitlines() if x.startswith('Negotiated TLS1.3 group: ')),None)
                    if negotiated is None:
                        negotiated=next((x.split(': ',1)[1].split(',',1)[0] for x in out.splitlines() if x.startswith('Peer Temp Key: ')),None)
                    verified='Verification: OK' in out and 'Verified peername: test.example' in out
                    signature=next((x.split(': ',1)[1] for x in out.splitlines() if x.startswith('Signature type: ')),None)
                    reason='hostname mismatch' if name=='wrong-host' else 'handshake failure'
                    passed=(result.returncode==0 and verified and negotiated==server_group and signature is not None and signature.startswith('rsa_')) if success else (result.returncode!=0 and reason in out.lower() and 'CONNECTION ESTABLISHED' not in out)
                    rows.append(dict(server_group=server_group,case=name,returncode=result.returncode,group=negotiated,peer_verified=verified,signature=signature,expected_success=success,passed=passed))
            finally:
                if server.poll() is None: server.terminate()
                try: server.wait(timeout=3)
                except subprocess.TimeoutExpired: server.kill(); server.wait(timeout=3)
    print(json.dumps(dict(openssl=version,results=rows),indent=2))
    return 0 if all(row['passed'] for row in rows) else 1
if __name__=='__main__': raise SystemExit(main())
