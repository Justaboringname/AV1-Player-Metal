import Foundation

func expect(_ link: String, _ id: String?) {
  let found = YouTube.videoID(in: link)
  guard found == id else {
    print("FAIL", link, "gave", found ?? "nothing")
    exit(1)
  }
}
expect("https://www.youtube.com/watch?v=dQw4w9WgXcQ", "dQw4w9WgXcQ")
expect("https://www.youtube.com/watch?list=PL1&v=dQw4w9WgXcQ&t=5s", "dQw4w9WgXcQ")
expect("  youtu.be/dQw4w9WgXcQ?si=x \n", "dQw4w9WgXcQ")
expect("https://m.youtube.com/shorts/dQw4w9WgXcQ", "dQw4w9WgXcQ")
expect("https://music.youtube.com/watch?v=dQw4w9WgXcQ", "dQw4w9WgXcQ")
expect("https://www.youtube.com/live/dQw4w9WgXcQ?feature=share", "dQw4w9WgXcQ")
expect("https://www.youtube.com/@channel", nil)
expect("https://www.youtube.com/watch?v=short", nil)
expect("https://www.youtube.com/watch?v=../../../etc", nil)
expect("https://youtube.com.evil.example/watch?v=dQw4w9WgXcQ", nil)
expect("https://notyoutube.com/watch?v=dQw4w9WgXcQ", nil)
expect("file:///watch?v=dQw4w9WgXcQ", nil)
expect("--exec=rm", nil)
expect("", nil)
print("PASS links")
