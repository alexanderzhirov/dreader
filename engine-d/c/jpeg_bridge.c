/* Independent libjpeg: narrow, non-exiting grayscale decode boundary.
 * No local paths or I/O are opened by this bridge; caller owns both buffers. */
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <setjmp.h>
#include <jpeglib.h>

struct pbimage_error {
    struct jpeg_error_mgr manager;
    jmp_buf jump;
    int warnings;
};
static void fail_jpeg(j_common_ptr cinfo)
{
    struct pbimage_error *error = (struct pbimage_error *)cinfo->err;
    longjmp(error->jump, 1);
}
static void record_message(j_common_ptr cinfo, int level)
{
    struct pbimage_error *error = (struct pbimage_error *)cinfo->err;
    if (level < 0) ++error->warnings;
}

int pbimage_jpeg_decode(const unsigned char *input, size_t length,
                        unsigned char *output, uint32_t width, uint32_t height)
{
    struct jpeg_decompress_struct *cinfo;
    struct pbimage_error *error;
    volatile int ok = 0;
    if (!input || !length || length > (16u * 1024u * 1024u) || !output ||
        !width || !height || width > 4096 || height > 4096 ||
        (uint64_t)width * height > (8u * 1024u * 1024u))
        return 0;
    /* setjmp must not leave modified automatic structs indeterminate.
       Both decoder states are independently allocated and remain valid
       for the error_longjmp cleanup path. */
    cinfo = calloc(1, sizeof(*cinfo));
    error = calloc(1, sizeof(*error));
    if (!cinfo || !error) {
        free(cinfo); free(error);
        return 0;
    }
    cinfo->err = jpeg_std_error(&error->manager);
    error->manager.error_exit = fail_jpeg;
    error->manager.emit_message = record_message;
    if (setjmp(error->jump)) {
        jpeg_destroy_decompress(cinfo);
        free(cinfo); free(error);
        return 0;
    }
    jpeg_create_decompress(cinfo);
    jpeg_mem_src(cinfo, input, (unsigned long)length);
    if (jpeg_read_header(cinfo, TRUE) != JPEG_HEADER_OK ||
        cinfo->image_width != width || cinfo->image_height != height ||
        cinfo->data_precision != 8 ||
        (cinfo->num_components != 1 && cinfo->num_components != 3))
        goto cleanup;
    cinfo->out_color_space = JCS_GRAYSCALE;
    cinfo->do_fancy_upsampling = FALSE;
    if (!jpeg_start_decompress(cinfo) || cinfo->output_width != width ||
        cinfo->output_height != height || cinfo->output_components != 1)
        goto cleanup;
    while (cinfo->output_scanline < height) {
        JSAMPROW row = output + (size_t)cinfo->output_scanline * width;
        if (jpeg_read_scanlines(cinfo, &row, 1) != 1)
            goto cleanup;
    }
    /* Libjpeg may inject an EOI for truncated input; warnings reject the
       resulting partial image instead of reporting it as valid. */
    ok = jpeg_finish_decompress(cinfo) && !error->warnings;
cleanup:
    jpeg_destroy_decompress(cinfo);
    free(cinfo); free(error);
    return ok;
}
