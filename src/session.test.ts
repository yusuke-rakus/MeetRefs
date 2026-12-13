import { describe, it, expect } from "vitest";
import { meeting, leavesMeeting } from "./meeting";
import { validCard } from "./session";
describe("meeting scope", () => {
  it("accepts just the meeting URL and stops on navigation", () => {
    const room = "abc-defg-hij";
    const url = "https://meet.google.com/" + room;
    expect(meeting(url + "?authuser=2")).toBe(room);
    expect(
      meeting("https://meet.google.com.example.com/" + room),
    ).toBeUndefined();
    expect(meeting("https://meet.google.com/")).toBeUndefined();
    expect(leavesMeeting(room, { url: url + "?authuser=2" })).toBe(false);
    expect(leavesMeeting(room, { url: "https://example.com" })).toBe(true);
    expect(
      leavesMeeting(room, { url: "https://meet.google.com/xyz-abcd-xyz" }),
    ).toBe(true);
    expect(leavesMeeting(room, { status: "loading" })).toBe(true);
  });
});
it("separates demo links from permitted provider links", () => {
  const card = { summary: "火曜で確定", source: "決定", url: "memo.html" };
  expect(validCard(card, false)).toBe(true);
  expect(validCard(card, true)).toBe(false);
  const url = "https://docs.google.com/document/d/abcdefghijk/edit";
  expect(validCard({ ...card, url }, true)).toBe(true);
  expect(validCard({ ...card, url }, false)).toBe(false);
  const file = "https://drive.google.com/file/d/abcdefghijk/view";
  expect(validCard({ ...card, url: file }, true)).toBe(true);
  expect(validCard({ ...card, url, summary: "長".repeat(101) }, true)).toBe(
    false,
  );
  for (const bad of [
    "javascript:alert(1)",
    file + "?next=example.org",
    file.replace(".com/", ".com.evil/"),
    file.replace("/view", "/edit"),
    url + "?next=example.org",
    url.replace(".com/", ".com.evil/"),
    "https://a.slack.com@x.test/archives/C111111/p1111111111111111",
  ])
    expect(validCard({ ...card, url: bad }, true)).toBe(false);
});

it("accepts public HTTPS sources in live mode and the demo source in demo mode", () => {
  const card = {
    summary: "星空フェスの開催日は8月24日です。",
    source: "開催案内",
    url: "https://events.example.org/guide",
    web: true as const,
  };
  expect(validCard(card, true)).toBe(true);
  expect(validCard(card, false)).toBe(false);
  expect(validCard({ ...card, web: undefined }, true)).toBe(false);
  expect(validCard({ ...card, url: "web-demo.html" }, false)).toBe(true);
  for (const url of [
    "web-demo.html",
    "https://localhost/",
    "https://127.0.0.1/",
    "http://events.example.org",
    "https://user@events.example.org/",
    "https://docs.google.com/document/d/abc123456789/edit",
    "https://events.example.org\\@evil.com",
    "javascript:alert(1)",
  ]) {
    expect(validCard({ ...card, url }, true)).toBe(false);
  }
});
