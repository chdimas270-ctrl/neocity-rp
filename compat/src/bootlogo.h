// The boot logo (bootlogo.mm, 2026-11-05): the window backends put it up as the game starts
#pragma once

// Main thread. hostView: the view it covers, a UIView * (iOS: the root view, over the game and the touch controls) or an
// NSView * (Mac: the game window's content view). Only the first call shows it (later ones move it to a new window's view).
void bootlogo_show(void *hostView);
