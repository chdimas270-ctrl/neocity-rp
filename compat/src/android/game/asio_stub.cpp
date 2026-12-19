// ASIO audio output is PC-only (-asio); the game still links its driver list. No drivers here.
#include "system/xtl.h"
#include "audioasiolib/asiolist.h"

AsioDriverList::AsioDriverList() {}
AsioDriverList::~AsioDriverList() {}
LONG AsioDriverList::asioOpenDriver(int, VOID **) { return DRVERR_DEVICE_NOT_FOUND; }
LONG AsioDriverList::asioCloseDriver(int) { return DRVERR_DEVICE_NOT_FOUND; }
LONG AsioDriverList::asioGetNumDev(VOID) { return 0; }
LONG AsioDriverList::asioGetDriverName(int, char *, int) { return DRVERR_DEVICE_NOT_FOUND; }
