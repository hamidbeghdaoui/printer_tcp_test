import zlib, struct, os

def png_pack(png_tag, data):
    chunk_head = png_tag + data
    return struct.pack('!I', len(data)) + chunk_head + struct.pack('!I', 0xFFFFFFFF & zlib.crc32(chunk_head))

def create_icon():
    width = 512
    height = 512
    
    # Simple solid background (Indigo) with a white box
    # Indigo: R=63, G=81, B=181
    
    raw_data = b''
    for y in range(height):
        # Filter type 0 (None) at start of each scanline
        raw_data += b'\x00'
        for x in range(width):
            if 128 < x < 384 and 128 < y < 384:
                # White box
                raw_data += b'\xff\xff\xff\xff'
            else:
                # Indigo background
                raw_data += b'\x3f\x51\xb5\xff' 

    # Valid PNG Signature
    png_sig = b'\x89PNG\r\n\x1a\n'
    
    # IHDR
    ihdr_data = struct.pack('!IIBBBBB', width, height, 8, 6, 0, 0, 0)
    
    # IDAT
    compressed = zlib.compress(raw_data)
    
    # IEND
    iend_data = b''
    
    with open('assets/icon.png', 'wb') as f:
        f.write(png_sig)
        f.write(png_pack(b'IHDR', ihdr_data))
        f.write(png_pack(b'IDAT', compressed))
        f.write(png_pack(b'IEND', iend_data))

if not os.path.exists('assets'):
    os.makedirs('assets')
create_icon()
