"""Spike S5 helper: read Keynote .iwa files as records (archive id, message type, references, payload)
and decode protobuf without a schema.

An .iwa file, once its Snappy chunks are decoded and joined, is a row of archives:
  varint length, ArchiveInfo, then one payload per MessageInfo.
ArchiveInfo  { 1: identifier, 2: repeated MessageInfo }
MessageInfo  { 1: type, 2: version (packed), 3: length, 4: field infos, 5: object refs (packed), 6: data refs (packed) }
"""
import os, struct, sys
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "s1"))
from iwa import decode_iwa


def varint(buf, pos):
    n = 0; shift = 0
    while True:
        b = buf[pos]; pos += 1
        n |= (b & 0x7F) << shift
        if not b & 0x80:
            return n, pos
        shift += 7


def fields(buf):
    """[(field number, wire type, value)] of one message. Raises on malformed input."""
    out = []; pos = 0
    while pos < len(buf):
        key, pos = varint(buf, pos)
        num, wt = key >> 3, key & 7
        if num == 0:
            raise ValueError("field 0")
        if wt == 0:
            v, pos = varint(buf, pos)
        elif wt == 1:
            v = buf[pos:pos + 8]; pos += 8
            if len(v) != 8: raise ValueError("short fixed64")
        elif wt == 2:
            ln, pos = varint(buf, pos)
            v = buf[pos:pos + ln]; pos += ln
            if len(v) != ln: raise ValueError("short bytes")
        elif wt == 5:
            v = buf[pos:pos + 4]; pos += 4
            if len(v) != 4: raise ValueError("short fixed32")
        else:
            raise ValueError("wire type %d" % wt)
        out.append((num, wt, v))
    return out


def get(fs, num):
    return [v for n, _, v in fs if n == num]


def first(fs, num, default=None):
    for n, _, v in fs:
        if n == num:
            return v
    return default


def packed(buf):
    out = []; pos = 0
    while pos < len(buf):
        v, pos = varint(buf, pos)
        out.append(v)
    return out


def f32(b):
    return struct.unpack("<f", b)[0]


class Record:
    __slots__ = ("file", "ident", "type", "payload", "objrefs", "datarefs", "index")

    def __repr__(self):
        return "<%s #%d type %d len %d>" % (self.file, self.ident, self.type, len(self.payload))


def read_file(path):
    raw = b"".join(decode_iwa(open(path, "rb").read()))
    name = os.path.basename(path)
    pos = 0; out = []
    while pos < len(raw):
        ln, pos = varint(raw, pos)
        info = fields(raw[pos:pos + ln]); pos += ln
        ident = first(info, 1)
        for i, mi in enumerate(get(info, 2)):
            m = fields(mi)
            r = Record()
            r.file = name; r.ident = ident; r.index = i
            r.type = first(m, 1); length = first(m, 3)
            r.objrefs = [x for v in get(m, 5) for x in packed(v)]
            r.datarefs = [x for v in get(m, 6) for x in packed(v)]
            r.payload = raw[pos:pos + length]; pos += length
            assert len(r.payload) == length
            out.append(r)
    assert pos == len(raw)
    return out


def read_index(folder):
    out = []
    for root, _, names in os.walk(folder):
        for n in sorted(names):
            if n.endswith(".iwa"):
                out += read_file(os.path.join(root, n))
    return out
