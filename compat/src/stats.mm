// compat_StatsInWorld: the game calls it once when a run reaches the world (cheat.cpp). Nothing is counted or sent.
extern "C" __attribute__((visibility("default"))) void compat_StatsInWorld(int online)
{
	(void)online;
}
