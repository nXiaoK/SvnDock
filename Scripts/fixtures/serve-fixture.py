#!/usr/bin/env python3
"""Expose one disposable fixture via svnserve inetd on an ephemeral loopback port."""

from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import socket
import subprocess
import sys
import tempfile

root = Path(sys.argv[1]).resolve()
if not root.is_relative_to(Path(tempfile.gettempdir()).resolve()) or not (root / "expected.json").is_file():
    sys.exit("svnserve requires a disposable fixture in the temporary directory")
configuration = root / "repo" / "conf"
(configuration / "svnserve.conf").write_text(
    "[general]\nanon-access = none\nauth-access = write\npassword-db = passwd\nrealm = SvnDock fixture\n"
)
(configuration / "passwd").write_text("[users]\nfixture = fixture-password\n")


def serve(connection):
    with connection:
        subprocess.run(
            [sys.argv[2], "--inetd", "--root", str(root)],
            stdin=connection, stdout=connection, check=False,
        )


# A single remote status request can open a second connection while its first
# session is still active. Accept both before waiting for either to finish.
with socket.create_server(("127.0.0.1", 0)) as server, ThreadPoolExecutor(max_workers=8) as workers:
    print(server.getsockname()[1], flush=True)
    while True:
        connection, _ = server.accept()
        workers.submit(serve, connection)
