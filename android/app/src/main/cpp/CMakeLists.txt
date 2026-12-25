cmake_minimum_required(VERSION 3.22.1)
project(music_sync_exfat C)

add_library(music_sync_exfat SHARED
    exfat_bridge.c
    fatfs/ff.c
    fatfs/ffunicode.c
)
target_compile_features(music_sync_exfat PRIVATE c_std_11)
target_compile_options(music_sync_exfat PRIVATE -Wall -Wextra)
