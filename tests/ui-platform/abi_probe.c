// Compile-only check against the exact SDK header. No device SDK structs
// are copied into D except the tested bitmap header and public icanvas.
#include <stddef.h>
#include <inkview.h>
#define CHECK(x, n) typedef char check_##x[(x == n) ? 1 : -1]
CHECK(EVT_INIT, 21);
CHECK(EVT_EXIT, 22);
CHECK(EVT_SHOW, 23);
CHECK(EVT_HIDE, 24);
CHECK(EVT_KEYPRESS, 25);
CHECK(EVT_KEYUP, 26);
CHECK(EVT_KEYPRESS_EXT, 40);
CHECK(EVT_KEYRELEASE_EXT, 41);
CHECK(EVT_POINTERUP, 29);
CHECK(EVT_POINTERDOWN, 30);
CHECK(EVT_POINTERMOVE, 31);
CHECK(EVT_ORIENTATION, 32);
CHECK(EVT_POINTERLONG, 34);
CHECK(EVT_POINTERHOLD, 35);
CHECK(EVT_REPAINT, 43);
CHECK(EVT_POINTERDRAG, 44);
CHECK(EVT_POINTERCANCEL, 45);
CHECK(EVT_PREVPAGE, 91);
CHECK(EVT_NEXTPAGE, 92);
CHECK(EVT_SAVESTATE, 155);
CHECK(IV_KEY_OK, 0x0a);
CHECK(IV_KEY_UP, 0x11);
CHECK(IV_KEY_DOWN, 0x12);
CHECK(IV_KEY_LEFT, 0x13);
CHECK(IV_KEY_RIGHT, 0x14);
CHECK(IV_KEY_MENU, 0x17);
CHECK(IV_KEY_PREV, 0x18);
CHECK(IV_KEY_NEXT, 0x19);
CHECK(IV_KEY_HOME, 0x1a);
CHECK(IV_KEY_BACK, 0x1b);
CHECK(IV_KEY_PREV2, 0x1c);
CHECK(IV_KEY_NEXT2, 0x1d);
CHECK(KBD_NORMAL, 0);
CHECK(PANEL_DISABLED, 0);
typedef char check_bitmap_header[(sizeof(ibitmap) == 8 &&
                                 offsetof(ibitmap, data) == 8 &&
                                 offsetof(ibitmap, depth) == 4 &&
                                 offsetof(ibitmap, scanline) == 6 &&
                                 __alignof__(ibitmap) == 2) ? 1 : -1];
typedef char check_canvas[(sizeof(icanvas) == 36 &&
    offsetof(icanvas,width) == 0 && offsetof(icanvas,height) == 4 &&
    offsetof(icanvas,scanline) == 8 && offsetof(icanvas,depth) == 12 &&
    offsetof(icanvas,clipx1) == 16 && offsetof(icanvas,clipx2) == 20 &&
    offsetof(icanvas,clipy1) == 24 && offsetof(icanvas,clipy2) == 28 &&
    offsetof(icanvas,addr) == 32) ? 1 : -1];
static void (*main_fn)(int (*)(int,int,int)) = InkViewMain;
static void (*draw_fn)(int,int,const ibitmap*) = DrawBitmap;
static void (*update_fn)(int,int,int,int) = PartialUpdate;
static void (*full_fn)(void) = FullUpdate;
static void (*hard_timer_fn)(const char*,void(*)(void),int) = SetHardTimer;
static void (*clear_timer_fn)(void(*)(void)) = ClearTimer;
static void (*orient_fn)(int) = SetOrientation;
static void (*kb_fn)(const char*,char*,int,int,void(*)(char*)) = OpenKeyboard;
static int (*width_fn)(void) = ScreenWidth;
static int (*height_fn)(void) = ScreenHeight;
static int (*get_orientation_fn)(void) = GetOrientation;
static void (*close_fn)(void) = CloseApp;
static void (*panel_type_fn)(int) = SetPanelType;
static int (*get_panel_type_fn)(void) = GetPanelType;
static int (*panel_offset_fn)(void) = PanelHeightFBOffset;
static void (*clip_fn)(int,int,int,int) = SetClip;
static void (*set_canvas_fn)(icanvas*) = SetCanvas;
static icanvas* (*get_canvas_fn)(void) = GetCanvas;
