/**
 * What names a post, which has no title: the first line of its text, or `empty` (the "No text" label)
 * when that line is empty. The drafts list and the breadcrumb trail both use it.
 */
export function postHeadline(text: string, empty: string): string {
  const head = text.split('\n')[0] ?? ''
  return head === '' ? empty : head
}
