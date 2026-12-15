// Reading the rows of Spotify's sheet: a row's words from its labels,
// its glyph from its image view or the small view at its leading edge, and whether Spotify has it grayed out; and the
// glyphs the stored rows carry. Shared by ContextMenu.x's ⋯ sheet and the Library's Create sheet.
//
// Threading: main thread only.
#import <UIKit/UIKit.h>

// One row of the sheet as read: a row of Spotify's table (`path`) or a control (`control`): one of the mod's in the
// table's header or footer, or a row of the Create sheet.
@interface SGRSheetRow : NSObject
@property (nonatomic, strong) NSIndexPath *path;
@property (nonatomic, weak) UIControl *control;
@property (nonatomic, copy) NSString *title, *subtitle, *identifier;
@property (nonatomic, strong) UIImage *image;
@property (nonatomic) BOOL enabled;
// The quick item this row is, by its row title in ContextMenu.x's quickItems(); nil for none.
@property (nonatomic, copy) NSString *quick;
@end

// Whether the view itself is drawn: not hidden, not faded out.
BOOL SGRContextMenuShows(UIView *view);

// The row's glyph as a template, for the menu to draw in its own color; nil for none.
UIImage *SGRContextMenuGlyph(UIView *root, NSString *title);

// The row of `table` at `path`, read off its cell; nil for a cell with no words.
SGRSheetRow *SGRContextMenuReadRow(UITableView *table, NSIndexPath *path, BOOL systemMenu);

// The Create sheet's rows (Components.UI.CreateMenuItemRow controls) under `root`, top to bottom, each titled by its
// title whatever badge Spotify sets beside it, in any language.
NSArray<SGRSheetRow *> *SGRContextMenuCreateRows(UIView *root);

// A glyph as a stored row keeps it, nil when it is too large to keep; and back.
NSData *SGRContextMenuGlyphData(UIImage *glyph);
UIImage *SGRContextMenuStoredGlyph(NSDictionary *row);
