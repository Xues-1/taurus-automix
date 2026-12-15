#pragma once
#include <math.h>
#include <stdbool.h>
#include <stddef.h>

static inline void SGRReduceKeyframeSpan(const double *samples, size_t components, const double *tolerance,
                                         bool *keep, size_t first, size_t last) {
    if (last <= first + 1) return;
    size_t split = first;
    double worst = 1;
    for (size_t i = first+1; i < last; i++) {
        double t = (double)(i-first)/(last-first);
        for (size_t c = 0; c < components; c++) {
            double a = samples[first*components+c], b = samples[last*components+c];
            double error = fabs(samples[i*components+c] - (a+(b-a)*t))/tolerance[c];
            if (!isfinite(error)) error = INFINITY;
            if (error > worst) { split = i; worst = error; }
        }
    }
    if (split == first) return;
    keep[split] = true;
    SGRReduceKeyframeSpan(samples,components,tolerance,keep,first,split);
    SGRReduceKeyframeSpan(samples,components,tolerance,keep,split,last);
}
static inline void SGRReduceLinearKeyframes(const double *samples, size_t count, size_t components,
                                            const double *tolerance, bool *keep) {
    if (!count) return;
    for (size_t i=0; i<count; i++) keep[i] = i == 0 || i == count-1;
    for (size_t c=0; c<components; c++) if (!(tolerance[c]>0) || !isfinite(tolerance[c])) {
        for (size_t i=0; i<count; i++) keep[i] = true;
        return;
    }
    SGRReduceKeyframeSpan(samples,components,tolerance,keep,0,count-1);
}
