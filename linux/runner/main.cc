#include "my_application.h"

int main(int argc, char** argv) {
  // Ensure WebKitGTK / GStreamer connect directly instead of failing TLS on local proxy env vars.
  g_unsetenv("http_proxy");
  g_unsetenv("https_proxy");
  g_unsetenv("all_proxy");
  g_unsetenv("HTTP_PROXY");
  g_unsetenv("HTTPS_PROXY");
  g_unsetenv("ALL_PROXY");
  g_setenv("no_proxy", "*", TRUE);
  g_setenv("NO_PROXY", "*", TRUE);

  g_autoptr(MyApplication) app = my_application_new();
  return g_application_run(G_APPLICATION(app), argc, argv);
}
