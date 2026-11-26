#!/bin/sh
set -eu

cd "$(dirname "$0")/.."
ROOT=$(pwd)
PREFIX="$ROOT/build/deps"
WORK="$ROOT/build/deps-src"
LOGS="$WORK/logs"
JOBS=$(sysctl -n hw.ncpu)
SDK=$(xcrun --sdk macosx --show-sdk-path)

export MACOSX_DEPLOYMENT_TARGET=15.0
export SDKROOT="$SDK"
export CC="$(xcrun -f clang)"
export CC_FOR_BUILD="$CC"
export CFLAGS="-O2 -arch arm64 -mmacosx-version-min=$MACOSX_DEPLOYMENT_TARGET -isysroot $SDK"
export CPPFLAGS="-I$PREFIX/include"
export LDFLAGS="-arch arm64 -mmacosx-version-min=$MACOSX_DEPLOYMENT_TARGET -isysroot $SDK -L$PREFIX/lib"
export PKG_CONFIG="pkg-config --static"
export PKG_CONFIG_LIBDIR="$PREFIX/lib/pkgconfig"
unset PKG_CONFIG_PATH CPATH LIBRARY_PATH 2>/dev/null || true
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin"

for tool in pkg-config autoreconf automake; do
    command -v "$tool" > /dev/null || { echo "$tool is required: brew install pkgconf autoconf automake libtool"; exit 1; }
done
if ! command -v libtoolize > /dev/null; then
    command -v glibtoolize > /dev/null || { echo "libtool is required: brew install libtool"; exit 1; }
    export LIBTOOLIZE=glibtoolize
fi

mkdir -p "$PREFIX/lib/pkgconfig" "$PREFIX/include" "$WORK" "$LOGS"

cat > "$PREFIX/lib/pkgconfig/libxml-2.0.pc" <<PC
Name: libxml-2.0
Description: libxml2 from the macOS SDK
Version: 2.9.13
Libs: -lxml2
Cflags: -I$SDK/usr/include/libxml2
PC

cat > "$PREFIX/lib/pkgconfig/zlib.pc" <<PC
Name: zlib
Description: zlib from the macOS SDK
Version: 1.2.12
Libs: -lz
Cflags:
PC

fetch() {
    name=$1 url=$2 sha=$3
    file="$WORK/$name.tarball"
    if ! { [ -f "$file" ] && echo "$sha  $file" | shasum -a 256 -c - > /dev/null 2>&1; }; then
        echo "Downloading $name…"
        curl -fsSL --retry 3 -o "$file.part" "$url"
        mv "$file.part" "$file"
        echo "$sha  $file" | shasum -a 256 -c - > /dev/null || { echo "$name: checksum mismatch"; rm -f "$file"; exit 1; }
    fi
    rm -rf "$WORK/$name"
    mkdir -p "$WORK/$name"
    tar -xf "$file" -C "$WORK/$name" --strip-components 1
}

step() {
    name=$1
    shift
    if [ -f "$PREFIX/.built-$name" ]; then
        echo "$name is already built"
        return
    fi
    echo "Building $name…"
    if ! (cd "$WORK/$name" && "$@") > "$LOGS/$name.log" 2>&1; then
        tail -30 "$LOGS/$name.log"
        echo "$name: build failed, log: $LOGS/$name.log"
        exit 1
    fi
    touch "$PREFIX/.built-$name"
}

fetch gmp https://ftpmirror.gnu.org/gmp/gmp-6.3.0.tar.xz \
    a3c2b80201b89e68616f4ad30bc66aee4927c3ce50e33929ca819d5c43538898
fetch libtasn1 https://ftpmirror.gnu.org/libtasn1/libtasn1-4.21.0.tar.gz \
    1d8a444a223cc5464240777346e125de51d8e6abf0b8bac742ac84609167dc87
fetch nettle https://ftpmirror.gnu.org/nettle/nettle-4.0.tar.gz \
    3addbc00da01846b232fb3bc453538ea5468da43033f21bb345cb1e9073f5094
fetch gnutls https://www.gnupg.org/ftp/gcrypt/gnutls/v3.8/gnutls-3.8.14.tar.xz \
    7e2d258071f5db9620aa7ff34259331d004f7beafa3eb18560cfaf60acfbf02a
fetch libtommath https://github.com/libtom/libtommath/releases/download/v1.3.0/ltm-1.3.0.tar.xz \
    296272d93435991308eb73607600c034b558807a07e829e751142e65ccfa9d08
fetch libtomcrypt https://github.com/libtom/libtomcrypt/archive/refs/tags/v1.18.2.tar.gz \
    d870fad1e31cb787c85161a8894abb9d7283c2a654a9d3d4c6d45a1eba59952c
fetch stoken https://github.com/stoken-dev/stoken/archive/refs/tags/v0.93.tar.gz \
    102e2d112b275efcdc20ef438670e4f24f08870b9072a81fda316efcc38aef9c
fetch openconnect https://www.infradead.org/openconnect/download/openconnect-9.21.tar.gz \
    5b32369467db6e5f317aa1ed12cfcbb81ed00bdbc765450b6bfcbdc300944a58

XML_CFLAGS="-I$SDK/usr/include/libxml2"

step gmp sh -c "./configure --prefix='$PREFIX' --disable-shared --enable-static --with-pic --disable-cxx \
    && make -j$JOBS && make install"

step libtasn1 sh -c "./configure --prefix='$PREFIX' --disable-shared --enable-static --disable-doc \
    --disable-valgrind-tests && make -j$JOBS -C lib && make -C lib install"

step nettle sh -c "./configure --prefix='$PREFIX' --disable-shared --enable-static \
    --disable-documentation --disable-openssl && make -j$JOBS && make install"

step gnutls sh -c "./configure --prefix='$PREFIX' --disable-shared --enable-static \
    --with-included-unistring --without-p11-kit --without-idn --without-tpm \
    --without-tpm2 --without-zlib --without-zstd --without-brotli --without-leancrypto --disable-doc --disable-tools \
    --disable-tests --disable-cxx --disable-nls --disable-libdane \
    --with-default-trust-store-file= --with-default-trust-store-dir= && make -j$JOBS && make install"

step libtommath sh -c "make -j$JOBS -f makefile CFLAGS='$CFLAGS' libtommath.a && \
    cp libtommath.a '$PREFIX/lib/' && cp tommath.h tommath_class.h tommath_superclass.h '$PREFIX/include/' 2>/dev/null || \
    cp libtommath.a '$PREFIX/lib/' && cp tommath*.h '$PREFIX/include/'"

step libtomcrypt sh -c "make -j$JOBS -f makefile CFLAGS='$CFLAGS -DUSE_LTM -DLTM_DESC -I$PREFIX/include' library && \
    cp libtomcrypt.a '$PREFIX/lib/' && cp src/headers/*.h '$PREFIX/include/'"

cat > "$PREFIX/lib/pkgconfig/libtomcrypt.pc" <<PC
prefix=$PREFIX
libdir=\${prefix}/lib
includedir=\${prefix}/include

Name: libtomcrypt
Description: LibTomCrypt
Version: 1.18.2
Libs: -L\${libdir} -ltomcrypt -ltommath
Cflags: -I\${includedir} -DLTM_DESC -DUSE_LTM
PC

step stoken sh -c "autoreconf -fi && ./configure --prefix='$PREFIX' --disable-shared --enable-static --without-gtk --with-tomcrypt --without-nettle \
    TOMCRYPT_CFLAGS='-I$PREFIX/include -DUSE_LTM -DLTM_DESC' TOMCRYPT_LIBS='-L$PREFIX/lib -ltomcrypt -ltommath' \
    LIBXML2_CFLAGS='$XML_CFLAGS' LIBXML2_LIBS='-lxml2' && make -j$JOBS && make install"

step openconnect sh -c "./configure --prefix='$PREFIX' --disable-shared --enable-static --with-gnutls --without-openssl \
    --disable-nls --without-libpskc --without-libpcsclite --without-gssapi --without-lz4 --without-libproxy \
    --without-json --with-stoken --with-vpnc-script=/etc/vpnc/vpnc-script \
    LIBXML2_CFLAGS='$XML_CFLAGS' LIBXML2_LIBS='-lxml2' ZLIB_CFLAGS='' ZLIB_LIBS='-lz' && \
    make -j$JOBS libopenconnect.la && make install-libLTLIBRARIES install-includeHEADERS install-pkgconfigDATA"

echo "$(pkg-config --static --libs openconnect) -liconv" > "$PREFIX/openconnect-ldflags.txt"
echo "Done: $PREFIX"
echo "Linker flags: $(cat "$PREFIX/openconnect-ldflags.txt")"
