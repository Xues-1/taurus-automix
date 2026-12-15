#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRPass.h"
#import "Redesigned/Kit/SGRSurface.h"

%ctor {
    if (!SGRedesignedUI()) return;
    if (!SGBelowiOS26()) return;
    SGRPassView(NSClassFromString(@"SongDNA_ReportPageImpl.DataSourcesCardView"), ^(UIView *v) {
        if ([v.accessibilityIdentifier isEqual:@"song-dna-report-data-sources-card"]) SGRSurfaceIn(v, 8);
    });
}
