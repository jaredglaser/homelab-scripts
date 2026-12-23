# proxy.py <target ip> <cut> <port file>: passes connections on to sshd. While the
# file <cut> exists, open connections are reset, and new ones after the server's banner.
# While the host is down, it takes connections and closes them, as docker-proxy does.
import os
import select
import socket
import struct
import sys
import threading

ip, cut, port_file = sys.argv[1:]
server = socket.create_server(('127.0.0.1', 0))
with open(port_file, 'w') as f:
    f.write(str(server.getsockname()[1]))


def serve(client):
    try:
        sshd = socket.create_connection((ip, 22))
    except OSError:
        client.recv(999)    # Closing with data unread would send a reset.
        client.close()
        return
    new_in_cut = os.path.exists(cut)
    left = 600
    while True:
        for side in select.select([client, sshd], [], [], 0.2)[0]:
            data = side.recv(left if new_in_cut and side is sshd else 65536)
            if not data:
                client.close()
                sshd.close()
                return
            (client if side is sshd else sshd).sendall(data)
            if side is sshd:
                left -= len(data)
        if left <= 0 if new_in_cut else os.path.exists(cut):
            # Without lingering, closing sends a reset.
            client.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack('ii', 1, 0))
            client.close()
            sshd.close()
            return


while True:
    threading.Thread(target=serve, args=(server.accept()[0],), daemon=True).start()
