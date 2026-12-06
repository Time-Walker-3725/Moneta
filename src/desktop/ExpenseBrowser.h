#pragma once
#import "Controls.h"
#include "moneta/storage/book_database.hpp"

@interface MNExpenseBrowser : NSViewController
- (instancetype)initWithDatabase:(moneta::BookDatabase&)db;
@end
