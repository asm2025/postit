Delivery history: one row per post and account, with what happened and what to do next.

**The consumer provides:** deliveries with state, attempt count, last error, time and remote URL.

- Say the reason under the status in plain words, mapped from the error `code`. Keep the raw code and request id in the detail view.
- Offer one action per row: Cancel while publishing, Retry after a failure, Reconnect when the account needs it, Open post once published.
- Numbers and times are `metric`, right-aligned.
- One failed account does not fail the post: the post reads "Partly published" and each account keeps its own row.
