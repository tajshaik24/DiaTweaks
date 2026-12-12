#import <Foundation/Foundation.h>

// The small window that follows a run's progress.json after Dia has quit. It belongs to the diapatch process
// `diapatch window` starts, so it outlives Dia, and it never writes to the run: it only reads.
// With failuresOnly it stays hidden unless the run fails or stalls.
int RunProgressWindow(NSString *home, NSString *runID, BOOL failuresOnly, BOOL (^diaRunning)(void));
