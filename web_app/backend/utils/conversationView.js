/**
 * The shape a conversation takes when it leaves the server.
 *
 * Deliberately NOT the stored document. `transcript` is the verbatim words of
 * a private conversation and it is served only by
 * /event-logs/conversations/:id/transcript, asked for on purpose; every list
 * that mentions a conversation says that words exist and stops there. Three
 * routes now answer with conversations -- the day's timeline, the day's
 * conversation list, and one person's interaction history -- and they must all
 * tell the reader the same thing, so the shape lives here rather than three
 * times over.
 */
function conversationFields(convo) {
  if (!convo) return {};
  return {
    conversation: {
      summary: convo.summary || null,
      topics: convo.topics || null,
      status: convo.summary_status || null,
      heard_seconds: convo.heard_seconds || 0,
      has_transcript: Boolean(convo.transcript),
      transcript_expired: Boolean(convo.transcript_expired_at),
    },
  };
}

module.exports = { conversationFields };
