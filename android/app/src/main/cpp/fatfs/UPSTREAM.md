FatFs R0.16 by ChaN, with upstream patches 1 and 2 applied to ff.c.

- https://elm-chan.org/fsw/ff/arc/ff16.zip
- https://elm-chan.org/fsw/ff/patch/ff16p1.diff
- https://elm-chan.org/fsw/ff/patch/ff16p2.diff

The redistribution notice is in the source headers. ffconf.h enables exFAT,
UTF-8 long file names, and variable sector sizes. The Android module does not
enable formatting. The application supplies the block device callbacks.
