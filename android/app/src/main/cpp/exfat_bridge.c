#include <jni.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "fatfs/ff.h"
#include "fatfs/diskio.h"

typedef struct {
    jobject disk;
    jmethodID read;
    jmethodID write;
    jmethodID sync;
    WORD sector_size;
    LBA_t sector_count;
    bool read_only;
    bool dirty;
    FATFS fs;
    FIL writer;
    bool writer_open;
} Volume;

// The Kotlin storage helper serializes all calls into FatFs. Close uses the
// same lock, and normal Stop waits for the bounded write to return.
static Volume volumes[FF_VOLUMES];
static _Thread_local JNIEnv *env;

static void throw_io(const char *message) {
    if (!(*env)->ExceptionCheck(env)) {
        jclass type = (*env)->FindClass(env, "java/io/IOException");
        if (type) (*env)->ThrowNew(env, type, message);
    }
}

static bool checked(FRESULT code, const char *operation) {
    if (code == FR_OK) return !(*env)->ExceptionCheck(env);
    char message[96];
    snprintf(message, sizeof(message), "exFAT %s failed (FatFs %d)", operation, code);
    if (!(*env)->ExceptionCheck(env)) {
        jclass type = (*env)->FindClass(env, "dev/musicsync/music_sync/ExFatFileSystemException");
        if (type) (*env)->ThrowNew(env, type, message);
    }
    return false;
}

DSTATUS disk_status(BYTE index) {
    if (index >= FF_VOLUMES || !volumes[index].disk) return STA_NOINIT;
    return volumes[index].read_only ? STA_PROTECT : 0;
}

DSTATUS disk_initialize(BYTE index) {
    return disk_status(index);
}

static DRESULT disk_transfer(BYTE index, void *buffer, LBA_t sector, UINT count, bool write) {
    if (index >= FF_VOLUMES || (*env)->ExceptionCheck(env)) return RES_NOTRDY;
    Volume *volume = &volumes[index];
    if (!volume->disk || sector >= volume->sector_count || count > volume->sector_count - sector) {
        return RES_PARERR;
    }
    if (write && volume->read_only) return RES_WRPRT;
    jobject bytes = (*env)->NewDirectByteBuffer(env, buffer, (jlong)count * volume->sector_size);
    if (!bytes) return RES_ERROR;
    jboolean ok = (*env)->CallBooleanMethod(env, volume->disk,
        write ? volume->write : volume->read, (jlong)sector, bytes);
    (*env)->DeleteLocalRef(env, bytes);
    return ok && !(*env)->ExceptionCheck(env) ? RES_OK : RES_ERROR;
}

DRESULT disk_read(BYTE index, BYTE *buffer, LBA_t sector, UINT count) {
    return disk_transfer(index, buffer, sector, count, false);
}

static DRESULT set_volume_dirty(BYTE index, bool dirty) {
    BYTE boot[FF_MAX_SS];
    DRESULT status = disk_transfer(index, boot, 0, 1, false);
    if (status != RES_OK) return status;
    // exFAT excludes VolumeFlags from the boot checksum.
    if (dirty) boot[106] |= 0x02;
    else boot[106] &= (BYTE)~0x02;
    return disk_transfer(index, boot, 0, 1, true);
}

DRESULT disk_write(BYTE index, const BYTE *buffer, LBA_t sector, UINT count) {
    if (index >= FF_VOLUMES || !volumes[index].disk) return RES_NOTRDY;
    Volume *volume = &volumes[index];
    if (volume->read_only) return RES_WRPRT;
    if (!volume->dirty) {
        DRESULT status = set_volume_dirty(index, true);
        if (status != RES_OK) return status;
        volume->dirty = true;
    }
    if (sector == 0 && count > 0) {
        // A FatFs update of PercentInUse must retain the dirty flag until sync.
        BYTE boot[FF_MAX_SS];
        memcpy(boot, buffer, volume->sector_size);
        boot[106] |= 0x02;
        DRESULT status = disk_transfer(index, boot, 0, 1, true);
        if (status != RES_OK || count == 1) return status;
        buffer += volume->sector_size;
        sector++;
        count--;
    }
    return disk_transfer(index, (void *)buffer, sector, count, true);
}

static bool sync_device(Volume *volume) {
    jboolean ok = (*env)->CallBooleanMethod(env, volume->disk, volume->sync);
    return ok && !(*env)->ExceptionCheck(env);
}

DRESULT disk_ioctl(BYTE index, BYTE command, void *buffer) {
    if (index >= FF_VOLUMES || !volumes[index].disk || (*env)->ExceptionCheck(env)) {
        return RES_NOTRDY;
    }
    Volume *volume = &volumes[index];
    switch (command) {
        case CTRL_SYNC:
            if (!sync_device(volume)) return RES_ERROR;
            if (volume->dirty) {
                DRESULT status = set_volume_dirty(index, false);
                if (status != RES_OK) return status;
                if (!sync_device(volume)) return RES_ERROR;
                volume->dirty = false;
            }
            return RES_OK;
        case GET_SECTOR_SIZE: *(WORD *)buffer = volume->sector_size; return RES_OK;
        case GET_SECTOR_COUNT: *(LBA_t *)buffer = volume->sector_count; return RES_OK;
        case GET_BLOCK_SIZE: *(DWORD *)buffer = 1; return RES_OK;
        default: return RES_PARERR;
    }
}

#define JNI_NAME(name) Java_dev_musicsync_music_1sync_ExFatVolume_##name

static Volume *get_volume(JNIEnv *jni, jint index) {
    env = jni;
    if (index < 0 || index >= FF_VOLUMES || !volumes[index].disk) {
        throw_io("exFAT volume is closed");
        return NULL;
    }
    return &volumes[index];
}

static bool path_from_java(jint index, jbyteArray source, char dest[4099]) {
    jsize size = (*env)->GetArrayLength(env, source);
    if (size < 1 || size > 4096) {
        throw_io("exFAT path is too long");
        return false;
    }
    dest[0] = (char)('0' + index);
    dest[1] = ':';
    (*env)->GetByteArrayRegion(env, source, 0, size, (jbyte *)(dest + 2));
    dest[size + 2] = '\0';
    if ((*env)->ExceptionCheck(env)) return false;
    if (dest[2] != '/' || memchr(dest + 2, 0, size)) {
        throw_io("Invalid exFAT path");
        return false;
    }
    return true;
}

JNIEXPORT jint JNICALL JNI_NAME(nativeMount)(
    JNIEnv *jni, jobject self, jobject disk, jint size, jlong count, jboolean read_only
) {
    (void)self;
    env = jni;
    for (jint index = 0; index < FF_VOLUMES; ++index) {
        Volume *volume = &volumes[index];
        if (volume->disk) continue;
        jclass cls = (*env)->GetObjectClass(env, disk);
        volume->read = (*env)->GetMethodID(env, cls, "readSectors", "(JLjava/nio/ByteBuffer;)Z");
        volume->write = (*env)->GetMethodID(env, cls, "writeSectors", "(JLjava/nio/ByteBuffer;)Z");
        volume->sync = (*env)->GetMethodID(env, cls, "sync", "()Z");
        if ((*env)->ExceptionCheck(env)) return -1;
        volume->disk = (*env)->NewGlobalRef(env, disk);
        if (!volume->disk) return -1;
        volume->sector_size = (WORD)size;
        volume->sector_count = (LBA_t)count;
        volume->read_only = read_only;
        char drive[] = {(char)('0' + index), ':', '\0'};
        FRESULT result = f_mount(&volume->fs, drive, 1);
        if (result == FR_OK && volume->fs.fs_type == FS_EXFAT && !(*env)->ExceptionCheck(env)) {
            return index;
        }
        f_mount(NULL, drive, 0);
        (*env)->DeleteGlobalRef(env, volume->disk);
        memset(volume, 0, sizeof(*volume));
        checked(result == FR_OK ? FR_NO_FILESYSTEM : result, "mount");
        return -1;
    }
    throw_io("No available exFAT slot");
    return -1;
}

JNIEXPORT void JNICALL JNI_NAME(nativeUnmount)(JNIEnv *jni, jobject self, jint index) {
    (void)self;
    Volume *volume = get_volume(jni, index);
    if (!volume) return;
    FRESULT result = volume->writer_open ? f_close(&volume->writer) : FR_OK;
    char drive[] = {(char)('0' + index), ':', '\0'};
    f_mount(NULL, drive, 0);
    (*env)->DeleteGlobalRef(env, volume->disk);
    memset(volume, 0, sizeof(*volume));
    checked(result, "close volume");
}

JNIEXPORT jint JNICALL JNI_NAME(nativeClusterSize)(JNIEnv *jni, jobject self, jint index) {
    (void)self;
    Volume *volume = get_volume(jni, index);
    return volume ? (jint)(volume->fs.csize * volume->sector_size) : 0;
}

JNIEXPORT jlong JNICALL JNI_NAME(nativeFree)(JNIEnv *jni, jobject self, jint index) {
    (void)self;
    Volume *volume = get_volume(jni, index);
    if (!volume) return 0;
    char drive[] = {(char)('0' + index), ':', '\0'};
    FATFS *fs;
    DWORD available;
    if (!checked(f_getfree(drive, &available, &fs), "free space")) return 0;
    return (jlong)available * fs->csize * volume->sector_size;
}

JNIEXPORT jobject JNICALL JNI_NAME(nativeList)(
    JNIEnv *jni, jobject self, jint index, jbyteArray path
) {
    (void)self;
    char full_path[4099];
    if (!get_volume(jni, index) || !path_from_java(index, path, full_path)) return NULL;
    jclass list_type = (*env)->FindClass(env, "java/util/ArrayList");
    jclass entry_type = (*env)->FindClass(env, "dev/musicsync/music_sync/ExFatEntry");
    if (!list_type || !entry_type) return NULL;
    jmethodID list_ctor = (*env)->GetMethodID(env, list_type, "<init>", "()V");
    jmethodID list_add = (*env)->GetMethodID(env, list_type, "add", "(Ljava/lang/Object;)Z");
    jmethodID entry_ctor = (*env)->GetMethodID(env, entry_type, "<init>", "([BZJ)V");
    if ((*env)->ExceptionCheck(env)) return NULL;
    jobject entries = (*env)->NewObject(env, list_type, list_ctor);
    if (!entries) return NULL;

    DIR directory;
    if (!checked(f_opendir(&directory, full_path), "open directory")) return NULL;
    FILINFO entry;
    FRESULT result;
    while (!(*env)->ExceptionCheck(env)) {
        result = f_readdir(&directory, &entry);
        if (!checked(result, "list directory") || !entry.fname[0]) break;
        jsize length = (jsize)strlen(entry.fname);
        jbyteArray name = (*env)->NewByteArray(env, length);
        if (!name) break;
        (*env)->SetByteArrayRegion(env, name, 0, length, (const jbyte *)entry.fname);
        jobject item = (*env)->NewObject(env, entry_type, entry_ctor, name,
            (jboolean)((entry.fattrib & AM_DIR) != 0), (jlong)entry.fsize);
        if (item) (*env)->CallBooleanMethod(env, entries, list_add, item);
        if (item) (*env)->DeleteLocalRef(env, item);
        (*env)->DeleteLocalRef(env, name);
    }
    f_closedir(&directory);
    return (*env)->ExceptionCheck(env) ? NULL : entries;
}

JNIEXPORT jint JNICALL JNI_NAME(nativeRead)(
    JNIEnv *jni, jobject self, jint index, jbyteArray path, jlong offset, jbyteArray bytes
) {
    (void)self;
    char full_path[4099];
    if (!get_volume(jni, index) || !path_from_java(index, path, full_path)) return 0;
    FIL file;
    if (!checked(f_open(&file, full_path, FA_READ), "open for reading")) return 0;
    UINT count = 0;
    if (checked(f_lseek(&file, (FSIZE_t)offset), "seek")) {
        jbyte *buffer = (*env)->GetByteArrayElements(env, bytes, NULL);
        if (buffer) {
            FRESULT status = f_read(&file, buffer, (*env)->GetArrayLength(env, bytes), &count);
            (*env)->ReleaseByteArrayElements(env, bytes, buffer, status == FR_OK ? 0 : JNI_ABORT);
            checked(status, "read");
        }
    }
    checked(f_close(&file), "close file");
    return (jint)count;
}

JNIEXPORT void JNICALL JNI_NAME(nativeBeginWrite)(
    JNIEnv *jni, jobject self, jint index, jbyteArray path
) {
    (void)self;
    char full_path[4099];
    Volume *volume = get_volume(jni, index);
    if (!volume || !path_from_java(index, path, full_path)) return;
    if (volume->writer_open) {
        throw_io("Another exFAT file is already being written");
        return;
    }
    volume->writer_open = checked(
        f_open(&volume->writer, full_path, FA_WRITE | FA_OPEN_EXISTING), "open for writing"
    );
}

JNIEXPORT void JNICALL JNI_NAME(nativeWrite)(
    JNIEnv *jni, jobject self, jint index, jlong offset, jbyteArray bytes, jint start, jint size
) {
    (void)self;
    Volume *volume = get_volume(jni, index);
    if (!volume) return;
    if (!volume->writer_open || start < 0 || size < 0 ||
        start > (*env)->GetArrayLength(env, bytes) - size) {
        throw_io("Invalid exFAT write");
        return;
    }
    if (f_tell(&volume->writer) != (FSIZE_t)offset &&
        !checked(f_lseek(&volume->writer, offset), "seek write position")) return;
    jbyte *buffer = (*env)->GetByteArrayElements(env, bytes, NULL);
    if (!buffer) return;
    UINT count;
    FRESULT result = f_write(&volume->writer, buffer + start, size, &count);
    (*env)->ReleaseByteArrayElements(env, bytes, buffer, JNI_ABORT);
    if (checked(result, "write") && count != (UINT)size) throw_io("exFAT volume is full");
}

JNIEXPORT void JNICALL JNI_NAME(nativeEndWrite)(
    JNIEnv *jni, jobject self, jint index, jboolean close
) {
    (void)self;
    Volume *volume = get_volume(jni, index);
    if (!volume || !volume->writer_open) return;
    FRESULT result = close ? f_close(&volume->writer) : f_sync(&volume->writer);
    if (close && result == FR_OK) volume->writer_open = false;
    checked(result, "flush file");
}

JNIEXPORT void JNICALL JNI_NAME(nativeChange)(
    JNIEnv *jni, jobject self, jint index, jint operation, jbyteArray path, jbyteArray destination
) {
    (void)self;
    char first[4099], second[4099];
    if (!get_volume(jni, index) || !path_from_java(index, path, first)) return;
    if (operation == 0) {
        FIL file;
        if (checked(f_open(&file, first, FA_CREATE_NEW | FA_WRITE), "create file"))
            checked(f_close(&file), "close new file");
    } else if (operation == 1) {
        checked(f_mkdir(first), "create directory");
    } else if (operation == 2) {
        checked(f_unlink(first), "delete");
    } else if (operation == 3 && path_from_java(index, destination, second)) {
        checked(f_rename(first, second), "rename");
    }
}
