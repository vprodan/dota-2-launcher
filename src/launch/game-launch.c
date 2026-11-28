// The app's experimental options that load the app's own libraries into the game (KosmicKrisp.swift, TextLibs.swift):
// starts the game as the game's own game/dota.sh does on macOS, with one difference: the folders of those libraries come
// first in DYLD_LIBRARY_PATH (the KosmicKrisp shim's run folder, the folder of the rebuilt text libraries, or both).
// The app becomes this program (execv) when Steam starts it as the game's launch option and an option takes effect
// (main.swift, gameLaunchCommand), so Steam keeps tracking the same process. dota.sh itself cannot be used: /bin/bash
// removes every DYLD_* variable from its environment (FINDINGS 2026-11-28).
//
// What dota.sh (build 6997) does on macOS, step by step, and what this program does for each:
//   DYLD_INSERT_LIBRARIES=$STEAM_DYLD_INSERT_LIBRARIES when that is set and the other is empty   same
//   DYLD_LIBRARY_PATH=<game>/bin/osx64:$DYLD_LIBRARY_PATH          [<shim folder>:][<library folder>:]<game>/bin/osx64:$DYLD_LIBRARY_PATH
//   GAMEEXE=bin/osx64/dota2.app/Contents/MacOS/dota2 unless GAMEEXE is set                      same
//   ulimit -n 2048 (soft and hard), ulimit -Ss 2048 (stack, soft, KiB)                          same
//   __GL_THREADED_OPTIMIZATIONS=1, multithread_glsl_compiler=1                                  same
//   cd <game>; run <game>/$GAMEEXE "$@" again while it exits with 42; exit with its status     same
//   (GAME_DEBUGGER and STEAM_RUNTIME_PREFIX, debugger hooks, are not reproduced: the app leaves a run with either set
//   to Steam's own command, gameDebuggerHook in Help.swift)
//
// Differences from dota.sh besides the two folders:
//   - "-" for a folder leaves it out. With "-" for the shim folder none of the KosmicKrisp parts below run (no
//     configuration check, no keeping of MoltenVK's cache file, no lock).
//   - The shim folder is used only when the loader and the driver's manifest named in its kosmickrisp.conf can be read;
//     otherwise the game starts without it, on MoltenVK. (The shim cannot fall back by itself: with its folder first
//     in DYLD_LIBRARY_PATH a dlopen of Valve's libMoltenVK.dylib finds the shim again.)
//   - The library folder is used only when it holds at least one library (*.dylib) and every one of them can be read
//     (the app bundles the ones its build lists, Resources/textlibs/libraries.txt); otherwise the game starts without
//     it, with its own text libraries.
//   - SIGTERM, SIGINT and SIGHUP are passed on to the game and this program waits for it, so the file below is put
//     back when Steam stops the tracked process. bash would end and leave the game running.
//
// One addition for KosmicKrisp: MoltenVK's pipeline cache file that the app installed
// (game/dota/shadercache/vulkan/shaders.cache.blob) is kept as it was. On KosmicKrisp the game rejects it ("UUID
// mismatch", starts fresh) and writes its own data there when it quits, which would leave MoltenVK a useless file until
// the app puts back its copy (FINDINGS 2026-11-30, "KosmicKrisp in the app"). So the file is cloned into the shim's run
// folder before the start and, when the game changed it, put back atomically (a copy next to it, then rename(2)) after
// the game ends. Nothing else in the install is touched. A second game-launch with the shim while one runs
// (game-launch.lock in the run folder) keeps nothing and leaves the first one's copy alone.
//
// Two environment variables are read, GAMEEXE and STEAM_DYLD_INSERT_LIBRARIES, because dota.sh reads them and Steam
// sets them: they are part of reproducing dota.sh, not switches of this app (its rule: no environment variable is a
// switch; the folders above come as arguments).
//
// Usage: game-launch <game folder> <shim folder or -> <library folder or -> [game arguments...]
#include <copyfile.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;

static int same_file(const struct stat *a, const struct stat *b) {
    return a->st_dev == b->st_dev && a->st_ino == b->st_ino && a->st_size == b->st_size &&
           a->st_mtimespec.tv_sec == b->st_mtimespec.tv_sec && a->st_mtimespec.tv_nsec == b->st_mtimespec.tv_nsec;
}

// whether the file a line "<key>=<path>" of the shim's configuration names can be read
static int conf_file_readable(const char *shim, const char *key) {
    char conf[PATH_MAX], line[PATH_MAX + 64];
    snprintf(conf, sizeof conf, "%s/kosmickrisp.conf", shim);
    FILE *f = fopen(conf, "r");
    if (!f) return 0;
    size_t n = strlen(key);
    int ok = 0;
    while (fgets(line, sizeof line, f)) {
        line[strcspn(line, "\n")] = 0;
        if (!strncmp(line, key, n) && line[n] == '=') { ok = line[n + 1] && !access(line + n + 1, R_OK); break; }
    }
    fclose(f);
    return ok;
}

// whether the folder holds text libraries (*.dylib) and every one of them can be read
static int libraries_readable(const char *dir) {
    DIR *d = opendir(dir);
    if (!d) return 0;
    char lib[PATH_MAX];
    int found = 0, ok = 1;
    struct dirent *e;
    while (ok && (e = readdir(d))) {
        size_t n = strlen(e->d_name);
        if (n <= 6 || strcmp(e->d_name + n - 6, ".dylib")) continue;
        found++;
        ok = snprintf(lib, sizeof lib, "%s/%s", dir, e->d_name) < (int)sizeof lib && !access(lib, R_OK);
    }
    closedir(d);
    return ok && found > 0;
}

static volatile sig_atomic_t child, asked_to_stop;
static void pass_on(int sig) { asked_to_stop = 1; if (child > 0) kill((pid_t)child, sig); }

int main(int argc, char **argv) {
    if (argc < 4) {
        fprintf(stderr, "usage: game-launch <game folder> <shim folder or -> <library folder or -> [game arguments...]\n");
        return 2;
    }
    const char *game = argv[1], *shim = argv[2], *libs = argv[3];
    int withShim = strcmp(shim, "-") != 0, withLibs = strcmp(libs, "-") != 0;

    const char *steamInsert = getenv("STEAM_DYLD_INSERT_LIBRARIES"), *insert = getenv("DYLD_INSERT_LIBRARIES");
    if (steamInsert && *steamInsert && !(insert && *insert)) setenv("DYLD_INSERT_LIBRARIES", steamInsert, 1);
    int useShim = 0;
    if (withShim) {
        char shimLib[PATH_MAX];
        snprintf(shimLib, sizeof shimLib, "%s/libMoltenVK.dylib", shim);
        useShim = !access(shimLib, R_OK) && conf_file_readable(shim, "loader") && conf_file_readable(shim, "icd");
        if (!useShim) fprintf(stderr, "game-launch: the shim, the loader or the driver's manifest cannot be read; the game starts on MoltenVK\n");
    }
    int useLibs = withLibs && libraries_readable(libs);
    if (withLibs && !useLibs) fprintf(stderr, "game-launch: the text libraries in %s cannot be read; the game starts with its own\n", libs);
    const char *old = getenv("DYLD_LIBRARY_PATH");
    char *path = NULL;
    if (asprintf(&path, "%s%s%s%s%s/bin/osx64:%s", useShim ? shim : "", useShim ? ":" : "", useLibs ? libs : "",
                 useLibs ? ":" : "", game, old ? old : "") < 0) return 1;
    setenv("DYLD_LIBRARY_PATH", path, 1);
    free(path);

    const char *exe = getenv("GAMEEXE");
    if (!exe || !*exe) exe = "bin/osx64/dota2.app/Contents/MacOS/dota2";
    char binary[PATH_MAX];
    snprintf(binary, sizeof binary, "%s/%s", game, exe);

    struct rlimit files = { 2048, 2048 };
    if (setrlimit(RLIMIT_NOFILE, &files)) perror("game-launch: ulimit -n 2048");
    struct rlimit stack;
    if (!getrlimit(RLIMIT_STACK, &stack)) { stack.rlim_cur = 2048 * 1024; if (setrlimit(RLIMIT_STACK, &stack)) perror("game-launch: ulimit -Ss 2048"); }

    setenv("__GL_THREADED_OPTIMIZATIONS", "1", 1);
    setenv("multithread_glsl_compiler", "1", 1);
    // KosmicKrisp only: MoltenVK's cache file, kept (an APFS clone when the run folder is on the same volume, else a copy)
    char blob[PATH_MAX], kept[PATH_MAX], staged[PATH_MAX];
    struct stat before;
    int keeping = 0;
    if (useShim) {
        snprintf(blob, sizeof blob, "%s/dota/shadercache/vulkan/shaders.cache.blob", game);
        snprintf(kept, sizeof kept, "%s/shaders.cache.blob.kept", shim);
        snprintf(staged, sizeof staged, "%s.game-launch", blob);
        char lockPath[PATH_MAX];
        snprintf(lockPath, sizeof lockPath, "%s/game-launch.lock", shim);
        int lock = open(lockPath, O_RDWR | O_CREAT | O_CLOEXEC, 0644);
        if (lock >= 0 && !flock(lock, LOCK_EX | LOCK_NB)) {
            unlink(kept);
            keeping = !stat(blob, &before) && !copyfile(blob, kept, NULL, COPYFILE_ALL | COPYFILE_CLONE);
        }
    }

    if (chdir(game)) { perror("game-launch: cd"); return 1; }

    // the game's arguments: argv[4...], with the binary in front
    char **args = calloc((size_t)argc, sizeof *args);
    if (!args) return 1;
    args[0] = binary;
    for (int i = 4; i < argc; i++) args[i - 3] = argv[i];
    // as bash: the game gets the default signal handling
    posix_spawnattr_t attr;
    posix_spawnattr_init(&attr);
    sigset_t none, all;
    sigemptyset(&none); sigfillset(&all);
    posix_spawnattr_setsigmask(&attr, &none);
    posix_spawnattr_setsigdefault(&attr, &all);
    posix_spawnattr_setflags(&attr, POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF);
    struct sigaction act;
    memset(&act, 0, sizeof act);
    act.sa_handler = pass_on;
    sigemptyset(&act.sa_mask);
    sigaction(SIGTERM, &act, NULL); sigaction(SIGINT, &act, NULL); sigaction(SIGHUP, &act, NULL);
    // a stop signal must reach the game or keep it from starting: the three are held back from just before the spawn
    // until `child` is set (delivered then, and passed on), and one that came while no game ran ends the loop
    sigset_t stops, earlier;
    sigemptyset(&stops); sigaddset(&stops, SIGTERM); sigaddset(&stops, SIGINT); sigaddset(&stops, SIGHUP);
    int status = 42;
    while (status == 42) {
        pid_t pid;
        sigprocmask(SIG_BLOCK, &stops, &earlier);
        if (asked_to_stop) { sigprocmask(SIG_SETMASK, &earlier, NULL); status = 128 + SIGTERM; break; }
        int e = posix_spawn(&pid, binary, NULL, &attr, args, environ);
        if (!e) child = pid;
        sigprocmask(SIG_SETMASK, &earlier, NULL);
        if (e) { fprintf(stderr, "game-launch: %s: %s\n", binary, strerror(e)); if (keeping) unlink(kept); return 127; }
        int w = 0, waited;
        // wait without reaping first: once the game is reaped its pid can be reused, and a stop signal that arrived
        // between the reap and `child = 0` would be passed on to a stranger. So the three are held back over the reap.
        siginfo_t ended;
        while (waitid(P_PID, (id_t)pid, &ended, WEXITED | WNOWAIT) < 0 && errno == EINTR) {}
        sigprocmask(SIG_BLOCK, &stops, &earlier);
        child = 0;
        while ((waited = waitpid(pid, &w, 0)) < 0 && errno == EINTR) {}
        sigprocmask(SIG_SETMASK, &earlier, NULL);
        if (waited < 0) { fprintf(stderr, "game-launch: waitpid: %s\n", strerror(errno)); status = 1; break; }
        status = WIFEXITED(w) ? WEXITSTATUS(w) : 128 + WTERMSIG(w);
    }
    if (keeping) {
        struct stat after;
        if (stat(blob, &after) || !same_file(&before, &after)) {
            if (!copyfile(kept, staged, NULL, COPYFILE_ALL | COPYFILE_CLONE) && !rename(staged, blob))
                fprintf(stderr, "game-launch: the game changed MoltenVK's cache file; put back as it was\n");
            else { perror("game-launch: putting back MoltenVK's cache file"); unlink(staged); }
        }
        unlink(kept);
    }
    return status;
}
