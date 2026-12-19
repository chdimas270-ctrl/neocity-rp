// Compiled into libgta5.so: what compat's activity code (macwin_android.cpp) calls after loading the game. -fvisibility=hidden keeps the game's own main private.
int main(int argc, char **argv);
extern "C" __attribute__((visibility("default"))) int macport_android_game_main(int argc, char **argv) { return main(argc, argv); }
