///|
pub extend TotalFloat64 with Eq::{equal}

///|
pub extend TotalFloat64 with Compare::{compare}

///|
pub extend TotalFloat64 with Hash::{hash}

///|
pub extend SqlValue with Eq::{equal}

///|
pub extend SqlValue with Compare::{compare}

///|
pub extend SqlValue with Hash::{hash}

///|
pub extend SqlValue with Show::{to_string}

///|
pub extend Row with Eq::{equal}

///|
pub extend Row with Compare::{compare}

///|
pub extend Row with Hash::{hash}

///|
pub extend SqlError with Eq::{equal}

///|
pub extend SqlError with Show::{to_string}
