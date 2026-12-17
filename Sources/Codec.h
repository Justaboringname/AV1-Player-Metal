#include <CoreMedia/CoreMedia.h>
#include <CoreVideo/CoreVideo.h>
typedef struct Decoder Decoder;
Decoder *decoder_open(int delay, int threads);
void decoder_free(Decoder *);
int feed(Decoder *, CMBlockBufferRef, int64_t);
void finish_input(Decoder *);
int receive(Decoder *, int64_t *);
CVPixelBufferRef frame(Decoder *) CF_RETURNS_RETAINED;

int metal_rows(void);
void set_gpu_mode(int);

int complete_pixels(Decoder *);

void check_p010(CVPixelBufferRef, int64_t);
