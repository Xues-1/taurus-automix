#include <assert.h>
#include <math.h>
#include <stdbool.h>
#include <stdio.h>

static double effective_tempo_delta(double bpmA, double bpmB,
                                    double *outFoldMultiplier,
                                    double *outStretchDelta) {
    if (!isfinite(bpmA) || !isfinite(bpmB) || bpmA <= 0 || bpmB <= 0) {
        if (outFoldMultiplier) *outFoldMultiplier = 1.0;
        if (outStretchDelta) *outStretchDelta = NAN;
        return NAN;
    }
    static const double kFactors[3] = { 0.5, 1.0, 2.0 };
    double bestFactor = 1.0;
    double bestDelta = INFINITY;
    bool foundInRange = false;

    for (int i = 0; i < 3; i++) {
        double foldedB = bpmB * kFactors[i];
        if (foldedB < 55.0 || foldedB > 190.0) continue;
        double denom = fmax(bpmA, foldedB);
        double delta = denom > 0 ? fabs(bpmA - foldedB) / denom : INFINITY;
        if (!foundInRange || delta < bestDelta) {
            foundInRange = true;
            bestDelta = delta;
            bestFactor = kFactors[i];
        }
    }
    double foldedB = bpmB * bestFactor;
    double denom = fmax(bpmA, foldedB);
    double delta = denom > 0 ? fabs(bpmA - foldedB) / denom : NAN;
    if (outFoldMultiplier) *outFoldMultiplier = bestFactor;
    if (outStretchDelta) *outStretchDelta = (foldedB > 0) ? fabs((bpmA / foldedB) - 1.0) : NAN;
    return delta;
}

int main(void) {
    double fold = 0.0, stretch = 0.0, d = 0.0;

    // 72 <-> 144 (exact half/double-time)
    d = effective_tempo_delta(72.0, 144.0, &fold, &stretch);
    assert(fabs(d - 0.0) < 1e-9);
    assert(fabs(fold - 0.5) < 1e-9);
    assert(fabs(stretch - 0.0) < 1e-9);

    d = effective_tempo_delta(144.0, 72.0, &fold, &stretch);
    assert(fabs(d - 0.0) < 1e-9);
    assert(fabs(fold - 2.0) < 1e-9);
    assert(fabs(stretch - 0.0) < 1e-9);

    // 75 <-> 150
    d = effective_tempo_delta(75.0, 150.0, &fold, &stretch);
    assert(fabs(d - 0.0) < 1e-9);
    assert(fabs(fold - 0.5) < 1e-9);

    // 72 <-> 140 (2.78% symmetric delta, Tier 3A compatible)
    d = effective_tempo_delta(72.0, 140.0, &fold, &stretch);
    assert(fabs(fold - 0.5) < 1e-9);
    assert(fabs(d - (2.0 / 72.0)) < 1e-6);
    assert(d <= 0.05);

    // 95 <-> 128 (clash -> Mode 3B Echo-Out)
    d = effective_tempo_delta(95.0, 128.0, &fold, &stretch);
    assert(fabs(fold - 1.0) < 1e-9);
    assert(d > 0.25);

    // Sanity clamp [55, 190] BPM: 45 <-> 90 (45 < 55 so 0.5*90=45 rejected -> fold 1.0)
    d = effective_tempo_delta(45.0, 90.0, &fold, &stretch);
    assert(fabs(fold - 1.0) < 1e-9);

    // 200 <-> 100 (2*100=200 > 190 rejected -> fold 1.0)
    d = effective_tempo_delta(200.0, 100.0, &fold, &stretch);
    assert(fabs(fold - 1.0) < 1e-9);

    printf("test_bpm_folding: ALL PASSED\n");
    return 0;
}
