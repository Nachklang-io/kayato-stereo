// What the app needs from the system and Blood has no package for: sound output, decoding of audio
// files and radio packets, and the window with the YouTube player. Everything else is Blood.
#pragma once
#include <stddef.h>
#include <stdint.h>

// Sound output: stereo float at `rate`, `count` buffers of `frames` frames each. 0 = ok, else the system's error.
int32_t kayato_out_open(uint32_t rate, uint32_t frames, uint32_t count);
// Hands over one full buffer; waits until the system has played an earlier one (at most one second: 1 = still busy).
int32_t kayato_out_push(const float *pcm, size_t len);
void kayato_out_close(void);

// Decodes an audio file to stereo 16 bit at 48 kHz. 0 = cannot be read.
uint64_t kayato_file_open(const uint8_t *path, size_t path_len);
int64_t kayato_file_read(uint64_t file, int16_t *pcm, size_t len); // samples written, 0 at the end, < 0 on an error
void kayato_file_close(uint64_t file);

// Decodes radio packets (kind 1 = MP3, 2 = AAC, 3 = HE-AAC) to stereo float at 48 kHz.
uint64_t kayato_radio_open(uint32_t kind, uint32_t rate, uint32_t channels, const uint8_t *config, size_t config_len);
int64_t kayato_radio_packet(uint64_t dec, const uint8_t *data, size_t len, uint32_t frames, float *pcm, size_t cap);
void kayato_radio_close(uint64_t dec);
// A radio stream (http or https). What arrives is kept until it is read; a listener who is slow holds the station back.
uint64_t kayato_stream_open(const uint8_t *url, size_t url_len);
int64_t kayato_stream_info(uint64_t s); // -1 no answer yet, -2 no station there, else bytes between two titles (0 = no titles)
int64_t kayato_stream_read(uint64_t s, uint8_t *into, size_t len); // bytes, 0 when there are none now, -1 when it ended
void kayato_stream_close(uint64_t s);

// One web request over the system's TLS, at most ten seconds; not on the main thread. `bearer` is a token or empty,
// `kind` the content type of `body`. 0 = no answer. Only https addresses are asked.
uint64_t kayato_fetch(const uint8_t *method, size_t method_len, const uint8_t *url, size_t url_len, const uint8_t *bearer, size_t bearer_len, const uint8_t *kind, size_t kind_len, const uint8_t *body, size_t body_len);
int32_t kayato_fetch_status(uint64_t reply);
int64_t kayato_fetch_read(uint64_t reply, uint8_t *into, size_t len); // bytes written, 0 at the end
void kayato_fetch_close(uint64_t reply);
void kayato_open_link(const uint8_t *url, size_t url_len); // in the default browser

// The main window: a borderless panel of the ui package, made fully transparent and an ordinary window among others.
void kayato_window_foot(double *place, size_t len); // middle of the lower edge
void kayato_window_put(double x, double y, double high); // puts it there, on a screen that is connected; high: of the stack with its cover shut
void kayato_window_room(double *box, size_t box_len); // free part of the screen: x, y, width, height
int32_t kayato_window_dress(const uint8_t *title, size_t title_len); // 1 once the window was found and prepared
void kayato_window_stand(double need, double share); // puts its lower edge where it stands, or lower by `share` of what is missing for `need` points above that edge to be on the screen
void kayato_window_solid(double wide, double high); // the part of it that takes clicks, in the middle of its lower edge; elsewhere they go to what lies behind
void kayato_window_carry(int32_t start); // the window follows the pointer; start = 1 when it is taken
int32_t kayato_window_seen(double *beyond, size_t len); // 1: the pointer is over the window; how much of it lies beyond the screen: left, top, right, bottom
void kayato_window_on_top(int32_t on);
void kayato_window_raise(const uint8_t *title, size_t len); // another window of the app, by its title
int32_t kayato_window_where(const uint8_t *title, size_t title_len, double *box, size_t len); // 1 and x, y, width, height of its content
int32_t kayato_window_lay(const uint8_t *title, size_t title_len, const double *box, size_t len); // puts it there if that is on a screen; 0: no such window yet

// The video window. Main thread only. `box` is x, y, width, height.
// Shows a YouTube video in the official player, in a window of its own, from second `from` on. An open window is used
// again. `box`: place and size of the window on the screen; without a size it opens in the middle. The kinds of
// kayato_video_do: 0 pause, 1 play, 2 jump to second x, 3 speed x, 4 volume x (0 to 100), 5 close the window.
int32_t kayato_video_show(const uint8_t *id, size_t id_len, double from, int32_t play, const double *box, size_t box_len);
void kayato_video_do(int32_t kind, double x);
// What the player said last: open, ready, state, second, its age in seconds, length, speed, error, and the window's
// place and size (12 numbers). Writes the video's number and its title, with a line break between them, into `name`
// and returns their length.
int32_t kayato_video_news(double *out, size_t out_len, uint8_t *name, size_t name_len);

// ---- the turntable on the graphics card, on a layer under the main window's own
int32_t kayato_stage_open(const uint8_t *program, size_t program_len); // main thread, after kayato_window_dress; 0 = no graphics card, or the program is refused
void kayato_stage_mesh(uint32_t part, const float *corners, size_t len); // eight numbers a corner; part 0 to 5
void kayato_stage_picture(uint32_t slot, const uint8_t *rgba, size_t len, uint32_t w, uint32_t h); // slot 0 to 7
void kayato_stage_place(const double *box, size_t box_len, uint32_t rate); // main thread: middle across from the window's middle, bottom, width, height in points; most pictures a second, 0 = as many as the screen shows
uint64_t kayato_stage_changes(void); // counts changes of place, size and pictures
int32_t kayato_stage_next(void); // waits for the next free picture; 0 = none now
double kayato_stage_beat(void); // seconds between two refreshes of the screen
void kayato_stage_draw(const float *look, size_t len); // draws into it and shows it

// ---- the turntable on the whole screen, where it turns in the hand or by itself (src/tt/spin.blood). Main thread, except where it says otherwise.
int32_t kayato_show_open(void); // on the screen that the stack is on; the stage draws there from now on. 0 = not possible
void kayato_show_close(void);
// Since the last call: the hand's way to the right and down in pixels, two fingers' turn to the left in radians, by how much
// they enlarged it, 1 while the hand holds it, 1 when the usual view is asked for; then the picture's width and height. Any thread.
void kayato_show_hand(double *out, size_t len);
// What the keys show. now: who turns it (0 the hand, 1 left, 2 right, 3 any way), turns a minute, 1 when the cover is open,
// the background by its number, 1 when it is blurred, 1 when there is a picture of one's own. words, a line each: the four
// ways, tempo, its unit, open the cover, shut it, background, blur, end, the seven backgrounds, another picture.
void kayato_show_tell(const double *now, size_t len, const uint8_t *words, size_t words_len);
int32_t kayato_show_back(const uint8_t *path, size_t len, int32_t soft); // the picture behind it, a file of any kind the system knows; empty: plain black. 0 = it cannot be read
int32_t kayato_show_cover(const uint8_t *rgba, size_t len, uint32_t w, uint32_t h, int32_t soft); // or this one
// What a hand asked for since the last call: 0 nothing, 1 the end, 2 another way, 3 another tempo, 4 the cover, 5 a background,
// 6 a picture of one's own, which kayato_show_file names, 7 blur on or off; the number is in value[0].
int32_t kayato_show_asked(double *value, size_t len);
int64_t kayato_show_file(uint8_t *into, size_t len); // the length of its path; 0 when there is none
double kayato_clock(void); // seconds of a clock that never jumps
void kayato_rank(uint32_t kind); // what the calling thread does: 0 sound, which must be ready in time, 1 pictures, 2 a helper that shares their locks
void kayato_awake(int32_t on); // main thread; on: something plays or moves, so the system shall not slow the app down while it is covered
void kayato_health(double *out, size_t len); // since the last call: times the sound ran dry, fewest blocks in hand, pictures of the turntable, longest time between two in ms, pictures that came late, longest work of the graphics card on one in ms, 1 while the turntable keeps to 60 a second

// ---- the sleeves that lean against the wall behind the stack, in a window of their own; all on the main thread
// One line of text as coverage, w x h bytes, as large as it fits; `font` is a file. 0 = not possible. Any thread.
int32_t kayato_text(const uint8_t *text, size_t text_len, const uint8_t *font, size_t font_len, uint32_t w, uint32_t h, int32_t middle, uint8_t *into, size_t into_len);
void kayato_wall_sleeve(uint64_t key, const uint8_t *title, size_t title_len, const uint8_t *rgba, size_t len, uint32_t w, uint32_t h, double wide, double high); // its true size in millimetres
void kayato_wall_row(const uint64_t *keys, size_t len); // from the front to the back; sleeves that are not named leave
void kayato_wall_scale(double point, int32_t shown); // points a millimetre, as on the stack
// What a hand did since the last call, and in key[0] with which sleeve: 0 nothing, 1 one click, 2 two clicks on the sleeve
// in front, 3 "full screen" in the little menu of the right mouse button; on the full screen 4 next picture, 5 the one
// before, 6 it was closed, 9 next version of the picture, 10 the one before. 7 is a click on the line that names the source.
int32_t kayato_wall_asked(uint64_t *key, size_t len);
void kayato_wall_words(const uint8_t *text, size_t len); // the menu's two lines: full screen, next picture
void kayato_wall_credit(const uint8_t *text, size_t len); // names the source of the sleeve in front, below it; empty takes the line away
// Shows a picture alone on the whole screen that the stack is on, or takes the place of the one that is there.
// `number` tells it from the others. `words` has six lines: what stands below it; then for the small panel of the (i)
// button who shows it, which version it is, the word for pixels, what stands there while the original is on its way
// (empty: this is the original), and what when it cannot be had.
void kayato_page_show(const uint8_t *rgba, size_t len, uint32_t w, uint32_t h, const uint8_t *words, size_t words_len, uint64_t number);

// The same picture as it was scanned, as a file of any kind the system knows: it takes the place of the one with this
// number as soon as it is decoded, without a change of its size on the screen. Any thread.
void kayato_page_fine(uint64_t number, const uint8_t *file, size_t len); // an empty file: it cannot be had
void kayato_page_tell(uint64_t number, const uint8_t *words, size_t len); // other words for the picture with this number
// How far the picture on the screen is enlarged; 1 = all of it is seen, 0 = there is none.
double kayato_page_zoom(void);

// ---- the scene in the window of the COVERS key: a stand, a ring or a flow of sleeves. What it knows and how it moves is
// in kayato_scene.h. Main thread, except where it says otherwise. A sleeve is known by its number.
// Its place in the window with this title, from the upper left: x, y, width, height; without a size it is hidden. 0 = no such window yet.
int32_t kayato_shelf_lay(const uint8_t *title, size_t title_len, const double *box, size_t box_len, uint32_t view, uint32_t design);
// All sleeves in their order, for each its flags (1 = smaller than the others) and the letter that begins before it, or 0;
// `front` is the place of the one in front, `stay`: it is the same sleeve as before.
void kayato_shelf_row(const uint64_t *keys, size_t len, const uint8_t *flags, size_t flags_len, const uint8_t *letters, size_t letters_len, uint32_t front, int32_t stay);
void kayato_shelf_name(uint64_t key, const uint8_t *text, size_t len); // name, line break, artist: stands on a sleeve without a picture
void kayato_shelf_photo(uint64_t key, const uint8_t *file, size_t len); // its front, as a file of any kind the system knows; empty: it is no longer needed. Any thread.
// Turns the front sleeve over: to a picture, or to its titles: name, artist, then a line each: place, tab, title, tab, length. Both empty: back to its front.
void kayato_shelf_page(uint64_t key, const uint8_t *file, size_t len, const uint8_t *titles, size_t titles_len);
void kayato_shelf_go(uint32_t i); // leafs to this place
void kayato_shelf_lift(double secs); // draws the front sleeve out for so long: its record is put on
void kayato_shelf_sign(const uint8_t *text, size_t len); // the word on the front of the crate
void kayato_shelf_logo(const uint8_t *rgba, size_t len, uint32_t w, uint32_t h); // or the logo
void kayato_shelf_state(double *out, size_t len); // where the row is, the place it goes to, 1 while something moves, 1 while the front sleeve is turned over
int32_t kayato_shelf_asked(void); // what a hand did since the last call: 0 nothing, 1 put the front one on, 2 turn it over, 3 the next view, 4 the whole screen, 5 the next design

// ---- settings: language, pictures, devices, other apps' sound, inputs, Home Assistant's token
int32_t kayato_german(void); // the first language of the Mac is German
// Reads a picture of any kind the system knows, fitted into max_w x max_h, as straight RGBA; size gets width and height. 0 = no.
int32_t kayato_picture(const uint8_t *path, size_t path_len, uint32_t max_w, uint32_t max_h, uint8_t *into, size_t into_len, int32_t *size, size_t size_len);
// The sound outputs (inputs = 0) or inputs of the Mac as lines "uid \t name \t channels \t 1 if it is the one in use \n".
int64_t kayato_devices(int32_t inputs, uint8_t *into, size_t len);
int32_t kayato_out_default(const uint8_t *uid, size_t uid_len); // makes it the Mac's output; 0 = done
// A second output beside the main one: slot 0 for A+B, slot 1 for PHONES.
int32_t kayato_side_open(uint32_t slot, const uint8_t *uid, size_t uid_len, uint32_t rate, uint32_t frames, uint32_t count);
void kayato_side_push(uint32_t slot, const float *pcm, size_t len); // never waits: a block without a free buffer is dropped, and so is one while the output opens or closes
void kayato_side_close(uint32_t slot);
// Sound that comes in: feed 0 is every other app of this Mac (they fall silent while it runs), feed 1 a sound card input.
int32_t kayato_apps_start(void);  // 0 running, 1 waiting for the permission, 2 no permission, 3 not possible
int32_t kayato_apps_spotify(void); // 1 while the Spotify app of this Mac plays into the feed
int32_t kayato_input_start(const uint8_t *uid, size_t uid_len, uint32_t left, uint32_t right); // 0 running, 1 waiting, 2 no permission, 3 not possible, 4 no such channel, 5 no such device
int32_t kayato_feed_state(uint32_t feed); // as above; -1 = stopped
double kayato_feed_rate(uint32_t feed);
int64_t kayato_feed_read(uint32_t feed, float *pcm, size_t len); // stereo floats copied, 0 when there are none
void kayato_feed_stop(uint32_t feed);
void kayato_privacy_open(void); // the page of the system's settings where the sound permission is given
// Home Assistant's access token lives in the keychain and is never handed out.
int32_t kayato_token_ask(uint32_t which, const uint8_t *title, size_t title_len, const uint8_t *text, size_t text_len, const uint8_t *ok, size_t ok_len, const uint8_t *no, size_t no_len); // 1 stored, 0 cancelled, -1 does not look like a token, -2 keychain refused
int32_t kayato_token_has(uint32_t which);
int32_t kayato_token_drop(uint32_t which);
uint64_t kayato_tube_find(const uint8_t *query, size_t query_len); // a search for videos with the key from the keychain (which = 1 above; 0 is Home Assistant's token); query is percent-encoded; to be read like kayato_fetch
// Asks api.discogs.com for a path without its first slash, with the key from the keychain (which = 2 above).
uint64_t kayato_discogs_find(const uint8_t *path, size_t path_len);
// A request to Home Assistant with the stored token; http is allowed here. Answer as in kayato_fetch.
uint64_t kayato_home_fetch(const uint8_t *method, size_t method_len, const uint8_t *url, size_t url_len, const uint8_t *body, size_t body_len, uint32_t seconds);
// Says one command of Home Assistant's WebSocket interface (a JSON object without "id") and waits for what comes back:
// the whole message of type "result". `url` is the same address as above, without a path. Status 200 with the message, 401
// when the token is refused, no answer (0) otherwise.
uint64_t kayato_home_say(const uint8_t *url, size_t url_len, const uint8_t *what, size_t what_len, uint32_t seconds);
// A line to Home Assistant that stays open until it is closed; 0 without a token or with a wrong address. Its state is
// 0 on its way, 1 signed in, 2 token refused, 3 lost. What is heard are whole messages, the oldest first, as replies with
// the status 200; 0 when there is none.
uint64_t kayato_line_open(const uint8_t *url, size_t url_len);
int32_t kayato_line_state(uint64_t line);
void kayato_line_say(uint64_t line, const uint8_t *what, size_t what_len);
uint64_t kayato_line_hear(uint64_t line);
void kayato_line_close(uint64_t line);
