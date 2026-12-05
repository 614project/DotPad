// DotPad's .NET host for Android: the equivalent of `dotnet exec <app.dll> [args...]`.
//
// Android only lets an app execute files from its native library directory, so this program is built
// with the NDK, packaged as lib/<abi>/libdotpadhost.so and extracted by the package installer. The .NET
// runtime itself (hostfxr, CoreCLR, the framework assemblies) lives in the app's files directory and is
// loaded from there with dlopen, which Android allows.
//
//   libdotpadhost.so exec <app.dll> [args...]
//
// DOTNET_ROOT must point at the runtime folder (host/fxr/<version>/libhostfxr.so, shared/...).

#include <dirent.h>
#include <dlfcn.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

typedef void *hostfxr_handle;

struct hostfxr_initialize_parameters {
    size_t size;
    const char *host_path;
    const char *dotnet_root;
};

typedef int (*hostfxr_initialize_for_dotnet_command_line_fn)(int argc, const char **argv,
                                                              const struct hostfxr_initialize_parameters *parameters,
                                                              hostfxr_handle *host_context_handle);
typedef int (*hostfxr_run_app_fn)(const hostfxr_handle host_context_handle);
typedef int (*hostfxr_close_fn)(const hostfxr_handle host_context_handle);

static int find_hostfxr(const char *root, char *out, size_t size) {
    char dir[PATH_MAX];
    snprintf(dir, sizeof dir, "%s/host/fxr", root);
    DIR *d = opendir(dir);
    if (!d) return 0;
    char best[256] = "";
    struct dirent *e;
    while ((e = readdir(d)) != NULL) {
        if (e->d_name[0] == '.') continue;
        // Versions are "major.minor.patch[-tag]"; a plain string comparison is enough for one bundled runtime.
        if (strcmp(e->d_name, best) > 0) snprintf(best, sizeof best, "%s", e->d_name);
    }
    closedir(d);
    if (!best[0]) return 0;
    snprintf(out, size, "%s/%s/libhostfxr.so", dir, best);
    return access(out, R_OK) == 0;
}

int main(int argc, char **argv) {
    if (argc < 3 || strcmp(argv[1], "exec") != 0) {
        fprintf(stderr, "usage: %s exec <app.dll> [args...]\n", argv[0]);
        return 2;
    }
    const char *root = getenv("DOTNET_ROOT");
    if (!root || !*root) {
        fprintf(stderr, "dotpadhost: DOTNET_ROOT is not set\n");
        return 2;
    }

    char fxr_path[PATH_MAX];
    if (!find_hostfxr(root, fxr_path, sizeof fxr_path)) {
        fprintf(stderr, "dotpadhost: no hostfxr under %s/host/fxr\n", root);
        return 2;
    }
    void *fxr = dlopen(fxr_path, RTLD_NOW | RTLD_LOCAL);
    if (!fxr) {
        fprintf(stderr, "dotpadhost: %s\n", dlerror());
        return 2;
    }
    hostfxr_initialize_for_dotnet_command_line_fn init =
        (hostfxr_initialize_for_dotnet_command_line_fn)dlsym(fxr, "hostfxr_initialize_for_dotnet_command_line");
    hostfxr_run_app_fn run = (hostfxr_run_app_fn)dlsym(fxr, "hostfxr_run_app");
    hostfxr_close_fn close_fn = (hostfxr_close_fn)dlsym(fxr, "hostfxr_close");
    if (!init || !run || !close_fn) {
        fprintf(stderr, "dotpadhost: hostfxr exports not found\n");
        return 2;
    }

    char self[PATH_MAX];
    ssize_t n = readlink("/proc/self/exe", self, sizeof self - 1);
    if (n <= 0) snprintf(self, sizeof self, "%s", argv[0]);
    else self[n] = '\0';

    struct hostfxr_initialize_parameters params = {sizeof params, self, root};
    hostfxr_handle handle = NULL;
    // argv[2] is the application, followed by its arguments.
    int rc = init(argc - 2, (const char **)(argv + 2), &params, &handle);
    if (rc < 0 || handle == NULL) {
        fprintf(stderr, "dotpadhost: failed to initialize the runtime (0x%x)\n", (unsigned)rc);
        if (handle) close_fn(handle);
        return 2;
    }
    rc = run(handle);
    close_fn(handle);
    return rc;
}
