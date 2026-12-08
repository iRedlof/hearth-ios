#include "brain_clock.h"

#if defined(__linux__)
#include <sys/timex.h>

long brain_clock_max_error_us(void) {
    struct timex txc = {0};
    if (adjtimex(&txc) < 0) {
        return -1;
    }
    return txc.maxerror;
}
#else
long brain_clock_max_error_us(void) {
    return -1;
}
#endif
