import os
import sys
import threading
import time

from watchdog.observers import Observer
from watchdog.events import FileSystemEventHandler

from indexer import (
    SUPPORTED_EXTENSIONS,
    delete_directory_from_index,
    delete_file_from_index,
    index_single_file,
    move_file_in_index,
    should_skip_path,
)

_state_lock = threading.Lock()
_MAX_TRACKED_PATHS = 5000
last_indexed = {}


def should_index(path):
    now = time.time()
    with _state_lock:
        if path in last_indexed and now - last_indexed[path] < 2:
            return False
        last_indexed[path] = now
        if len(last_indexed) > _MAX_TRACKED_PATHS:
            cutoff = now - 60
            stale = [k for k, ts in last_indexed.items() if ts < cutoff]
            for k in stale:
                del last_indexed[k]
            if len(last_indexed) > _MAX_TRACKED_PATHS:
                last_indexed.clear()
                last_indexed[path] = now
        return True


class FileChangeHandler(FileSystemEventHandler):

    def process_file(self, path):
        try:
            path = path.strip()
            if should_skip_path(path):
                return

            ext = os.path.splitext(path)[1].lower()
            if ext not in SUPPORTED_EXTENSIONS:
                return

            if not should_index(path):
                return

            print(f"INDEXING: {path}", file=sys.stderr, flush=True)
            index_single_file(path)
            print(f"INDEXED: {path}", file=sys.stderr, flush=True)

        except Exception as e:
            print(f"INDEX ERROR: {path}", file=sys.stderr, flush=True)
            print(e, file=sys.stderr, flush=True)

    def on_created(self, event):
        if event.is_directory:
            return
        print(f"NEW FILE: {event.src_path}")
        self.process_file(event.src_path)

    def on_modified(self, event):
        if event.is_directory:
            return
        print(f"MODIFIED: {event.src_path}")
        self.process_file(event.src_path)

    def on_deleted(self, event):
        print(f"DELETED: {event.src_path}")
        if event.is_directory:
            delete_directory_from_index(event.src_path)
            return
        delete_file_from_index(event.src_path)

    def on_moved(self, event):
        print(f"MOVED: {event.src_path} -> {event.dest_path}")
        if event.is_directory:
            # Stale rows under the old directory are removed; files under the
            # new location are picked up by the next sync or their own events.
            delete_directory_from_index(event.src_path)
            for root, dirs, files in os.walk(event.dest_path):
                dirs[:] = [d for d in dirs if not d.startswith(".")]
                for name in files:
                    self.process_file(os.path.join(root, name))
            return
        try:
            carried = move_file_in_index(event.src_path, event.dest_path)
        except Exception as exc:
            print(f"MOVE CARRY-OVER FAILED: {exc}", file=sys.stderr, flush=True)
            carried = False
        if not carried:
            delete_file_from_index(event.src_path)
            self.process_file(event.dest_path)


def start_watcher(folder):
    event_handler = FileChangeHandler()
    observer = Observer()
    observer.schedule(event_handler, folder, recursive=True)
    observer.start()
    print(f"Watching folder: {folder}")
    return observer


def start_watchers(folders):
    observers = []
    for folder in folders:
        if os.path.isdir(folder):
            observers.append(start_watcher(folder))
    return observers


def stop_watcher(observer):
    if observer:
        observer.stop()
        observer.join()
        print("Watcher stopped")


def stop_watchers(observers):
    for observer in observers:
        stop_watcher(observer)
