#!/usr/bin/env python3
# =============================================================================
# mitm-proxy.py — Someone in the middle, for run-loopback.sh (DEVICES.md D2)
# =============================================================================
# Relays TCP between the receiver and the Mac (127.0.0.1 only) and changes the
# handshake on the way, as an attacker on the network could. Length and CRC are
# fixed up, so only the transcript hash can notice.
#
#   tampered-id     one bit of the Mac's ID in KEY_EXCHANGE
#   stripped        the Mac's records removed from KEY_EXCHANGE and its
#                   "reads extensions" flag cleared: it looks like a 0.1.0 Mac
#   stripped-hello  the receiver's records removed from HELLO
#
#   mitm-proxy.py <listen-port> <mac-port> <mode>
# =============================================================================
import socket
import struct
import sys
import threading
import zlib

HEADER = 28
HELLO, KEY_EXCHANGE = 0x01, 0x80
HELLO_SIZE, KEY_EXCHANGE_SIZE = 162, 73


def read_exactly(sock, n):
    data = b""
    while len(data) < n:
        chunk = sock.recv(n - len(data))
        if not chunk:
            return None
        data += chunk
    return data


def rebuild(header, payload):
    header = bytearray(header)
    header[20:24] = struct.pack("<I", len(payload))
    header[24:28] = b"\0\0\0\0"
    crc = zlib.crc32(bytes(header) + payload) & 0xFFFFFFFF
    header[24:28] = struct.pack("<I", crc)
    return bytes(header) + payload


def change(direction, header, payload, mode):
    kind = header[5]
    if direction == "pc->mac" and kind == HELLO and mode == "stripped-hello" and len(payload) > HELLO_SIZE:
        print(f"[Proxy] HELLO: removed {len(payload) - HELLO_SIZE} bytes of extension", flush=True)
        return rebuild(header, payload[:HELLO_SIZE])
    if direction == "mac->pc" and kind == KEY_EXCHANGE and len(payload) >= KEY_EXCHANGE_SIZE:
        if mode == "stripped":
            changed = bytearray(payload[:KEY_EXCHANGE_SIZE])
            changed[1] = 0   # the flag: "this Mac reads extensions"
            print(f"[Proxy] KEY_EXCHANGE: removed {len(payload) - KEY_EXCHANGE_SIZE} bytes of identity, "
                  "cleared the flag", flush=True)
            return rebuild(header, bytes(changed))
        if mode == "tampered-id":
            changed = bytearray(payload)
            pos = KEY_EXCHANGE_SIZE
            while pos + 2 <= len(changed):
                kind_, size = changed[pos], changed[pos + 1]
                if kind_ == 0x03 and size == 16 and pos + 2 + size <= len(changed):
                    changed[pos + 2] ^= 0x01
                    print("[Proxy] KEY_EXCHANGE: flipped one bit of the Mac's ID", flush=True)
                    return rebuild(header, bytes(changed))
                pos += 2 + size
            print("[Proxy] KEY_EXCHANGE without an ID record: unchanged", flush=True)
    return header + payload


def pump(source, target, direction, mode):
    try:
        while True:
            header = read_exactly(source, HEADER)
            if header is None:
                break
            (length,) = struct.unpack_from("<I", header, 20)
            payload = read_exactly(source, length) if length else b""
            if payload is None:
                break
            target.sendall(change(direction, header, payload, mode))
    except OSError:
        pass
    finally:
        for s in (source, target):
            try:
                s.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass


def main():
    listen_port, mac_port, mode = int(sys.argv[1]), int(sys.argv[2]), sys.argv[3]
    server = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    server.bind(("127.0.0.1", listen_port))
    server.listen(4)
    print(f"[Proxy] {mode}: 127.0.0.1:{listen_port} -> 127.0.0.1:{mac_port}", flush=True)
    while True:
        pc, _ = server.accept()
        try:
            mac = socket.create_connection(("127.0.0.1", mac_port))
        except OSError:
            pc.close()
            continue
        for s in (pc, mac):
            s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        threading.Thread(target=pump, args=(pc, mac, "pc->mac", mode), daemon=True).start()
        threading.Thread(target=pump, args=(mac, pc, "mac->pc", mode), daemon=True).start()


if __name__ == "__main__":
    main()
