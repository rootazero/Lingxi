//! 小端无对齐整数别名。所有磁盘结构体只用这些类型，保证结构体无填充、任意偏移可读。
use zerocopy::byteorder::LittleEndian;

pub type U16 = zerocopy::byteorder::U16<LittleEndian>;
pub type U32 = zerocopy::byteorder::U32<LittleEndian>;
pub type U64 = zerocopy::byteorder::U64<LittleEndian>;
