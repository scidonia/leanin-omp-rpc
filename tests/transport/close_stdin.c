/* The fake child's stdin-close shim: closes this process's own stdin read end with `close(0)`, so a
   transport write to the child's stdin fails deterministically with no reader while the child stays alive.
   Lean 4.35.0 exposes no close on `IO.FS.Handle` or `IO.FS.Stream`, so the close lives here as a minimal
   extern. Returns `true` when the descriptor was closed and `false` otherwise; a failed close is not
   retried, because the descriptor's state after the failure is unspecified. */

#include <lean/lean.h>
#include <unistd.h>

LEAN_EXPORT lean_object *np_fake_child_close_stdin(void) {
  return lean_io_result_mk_ok(lean_box(close(0) == 0 ? 1 : 0));
}
