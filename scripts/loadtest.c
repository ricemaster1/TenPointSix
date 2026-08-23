// Pre-flight: dlopen the tweak in a throwaway (non-Finder) process — the dylib's constructor runs
// its bundle-id guard and must no-op WITHOUT crashing. This is exactly what ammonia does when it
// injects into SecurityAgent/etc. If this prints "dlopen OK", load into non-Finder procs is safe.
#include <dlfcn.h>
#include <stdio.h>
int main(int argc, char **argv) {
    if (argc < 2) { fprintf(stderr, "usage: loadtest <dylib>\n"); return 2; }
    void *h = dlopen(argv[1], RTLD_NOW);
    if (!h) { fprintf(stderr, "dlopen FAILED: %s\n", dlerror()); return 1; }
    printf("dlopen OK (constructor ran, no crash)\n");
    return 0;
}
