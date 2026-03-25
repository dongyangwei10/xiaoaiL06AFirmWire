#!/bin/sh


LIBSTDCPP_OLD=$(basename $(ls $ROOTFS/lib/libstdc++.so.6.0.*))
LIBSTDCPP_NEW=$(basename $(ls $ROOTFS/usr/lib/libstdc++.so.6.0.*))

if [ -n "${LIBSTDCPP_OLD}" ] && [ -n "${LIBSTDCPP_NEW}" ]; then
  echo "[*] Replacing libstdc++"
  rm -vf $ROOTFS/lib/$LIBSTDCPP_OLD
  ln -svf ../usr/lib/$LIBSTDCPP_NEW $ROOTFS/lib/$LIBSTDCPP_OLD
fi

LIBC_VERSIONS=$(find $ROOTFS/lib -name 'libc-*.so' -type f -exec basename {} \; | cut -d '-' -f2 | sort -n -r)
LIBC_NEW=$(echo $LIBC_VERSIONS | awk '{print $1}')
LIBC_OLD=$(echo $LIBC_VERSIONS | awk '{print $2}')

if [ "$LIBC_NEW" = "$LIBC_OLD" ]; then
  echo "[*] Found unique libc version $LIBC_NEW, skipping."
  exit
fi

if [ -z "$LIBC_OLD" ]; then
  echo "[*] libc not found (musl?), skipping."
  exit
fi

echo "[!] Replacing libc version $LIBC_OLD by $LIBC_NEW"
for FILE in $ROOTFS/lib/*${LIBC_OLD}; do
  rm -f $FILE
  FILENAME=$(basename $FILE)
  NEW_FILENAME=$(echo $FILENAME | sed "s/${LIBC_OLD}/${LIBC_NEW}/")
  ln -svf $NEW_FILENAME $ROOTFS/lib/$FILENAME
done
