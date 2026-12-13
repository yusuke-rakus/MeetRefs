export function meeting(url?: string) {
  return url?.match(
    /^https:\/\/meet\.google\.com\/([a-z]{3}-[a-z]{4}-[a-z]{3})(?:[?#]|$)/,
  )?.[1];
}
export function leavesMeeting(id: string, change: chrome.tabs.OnUpdatedInfo) {
  return (
    change.status === "loading" ||
    (change.url !== undefined && meeting(change.url) !== id)
  );
}
