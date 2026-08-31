// dlopen the tweak in a non-Finder process, as ammonia does everywhere: its constructor must no-op cleanly
#include <dlfcn.h>
#include <stdio.h>
int main(int argc, char **argv) {
    if (argc < 2) { fprintf(stderr, "usage: loadtest <dylib>\n"); return 2; }
    void *h = dlopen(argv[1], RTLD_NOW);
    if (!h) { fprintf(stderr, "dlopen FAILED: %s\n", dlerror()); return 1; }
    printf("dlopen OK (constructor ran, no crash)\n");
    return 0;
}
