enum SmbListingPhase { transport, connection, open, page, close, complete }

typedef SmbListingTiming = ({
  SmbListingPhase phase,
  Duration elapsed,
  int? rows,
});
