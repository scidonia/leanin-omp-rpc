/* The fake wrapper's exec shim: replaces the wrapper process with the child program and its
   argument vector, inheriting the wrapper's environment and standard descriptors. Lean exposes
   no exec on its IO API, so the exec lives here as a minimal extern. Returns the `execve` error
   number on failure (`execve` does not return on success). */

#include <errno.h>
#include <lean/lean.h>
#include <stdlib.h>
#include <unistd.h>

extern char **environ;

LEAN_EXPORT lean_object *np_fake_wrapper_exec(lean_object *path, lean_object *argv) {
  size_t argc = lean_array_size(argv);
  char **cargv = (char **)malloc((argc + 1) * sizeof(char *));
  if (cargv == NULL) {
    return lean_io_result_mk_ok(lean_box((size_t)ENOMEM));
  }
  for (size_t i = 0; i < argc; i++) {
    lean_object *arg = lean_array_fget_borrowed(argv, lean_box(i));
    cargv[i] = (char *)lean_string_cstr(arg);
  }
  cargv[argc] = NULL;
  execve(lean_string_cstr(path), cargv, environ);
  int err = errno;
  free(cargv);
  return lean_io_result_mk_ok(lean_box((size_t)err));
}
