/// Bounded thread pool and reaped daemon thread helper.
///
/// On Windows, LDC/DMD druntime's `thread_entryPoint` calls `Thread.remove(obj)`
/// when a thread exits (clearing `next`/`prev` without closing `m_hndl`).
/// Later, `Thread.~this()` sees `destructBeforeDtor() == true` and skips
/// `CloseHandle(m_hndl)`, leaking one kernel `Thread` handle per unjoined
/// `new Thread(...).start()`. Only `Thread.join()` closes `m_hndl`.
///
/// Short-lived HTTP/static requests run on a fixed `WorkerPool` (zero new OS
/// threads per request), and long-lived threads (IPC sessions, SSE streams,
/// background update checks) use `spawnReapedDaemon`, whose finished threads
/// are queued and cleaned up via `join(false)` in `reapFinishedThreads()`.
module rundock.engine.threads;

import core.sync.condition : Condition;
import core.sync.mutex : Mutex;
import core.thread : Thread;

private __gshared Mutex reaperMtx;
private __gshared Thread[] finishedThreads;

shared static this()
{
	reaperMtx = new Mutex();
}

/// Join and release OS handles for all threads registered as finished.
/// Safe to call periodically from the engine tick loop or before spawning new threads.
void reapFinishedThreads() nothrow
{
	Thread[] batch;
	try
	{
		if (reaperMtx is null)
			return;
		synchronized (reaperMtx)
		{
			if (finishedThreads.length == 0)
				return;
			batch = finishedThreads;
			finishedThreads = null;
		}
		foreach (t; batch)
		{
			if (t is null)
				continue;
			try
				t.join(false);
			catch (Throwable)
			{
			}
		}
	}
	catch (Throwable)
	{
	}
}

private void registerFinished(Thread self) nothrow
{
	if (self is null || reaperMtx is null)
		return;
	try
	{
		synchronized (reaperMtx)
			finishedThreads ~= self;
	}
	catch (Throwable)
	{
	}
}

/// Spawn a daemon thread that registers itself for reaping on exit so its OS
/// thread handle is closed via `join(false)` instead of leaking forever.
Thread spawnReapedDaemon(void delegate() fn)
{
	reapFinishedThreads();
	auto t = new Thread(() {
		scope (exit)
			registerFinished(Thread.getThis());
		fn();
	});
	t.isDaemon = true;
	t.start();
	return t;
}

/// Fixed-size pool of reusable daemon worker threads backed by a FIFO task queue.
final class WorkerPool
{
	private Mutex mtx;
	private Condition cond;
	private void delegate()[] queue;
	private Thread[] workers;
	private bool stopping;

	this(size_t count = 8)
	{
		if (count == 0)
			count = 1;
		mtx = new Mutex();
		cond = new Condition(mtx);
		workers.length = count;
		foreach (i; 0 .. count)
		{
			auto t = new Thread(&workerLoop);
			t.isDaemon = true;
			workers[i] = t;
			t.start();
		}
	}

	private void workerLoop()
	{
		while (true)
		{
			void delegate() task;
			synchronized (mtx)
			{
				while (queue.length == 0 && !stopping)
					cond.wait();
				if (queue.length == 0 && stopping)
					return;
				task = queue[0];
				queue = queue[1 .. $];
			}
			try
				task();
			catch (Throwable)
			{
			}
		}
	}

	/// Enqueue `task` for execution on the next idle worker.
	void submit(void delegate() task)
	{
		if (task is null)
			return;
		synchronized (mtx)
		{
			if (stopping)
				return;
			queue ~= task;
			cond.notify();
		}
	}

	/// Stop accepting tasks, drain queued items, and join all worker threads.
	void shutdown()
	{
		Thread[] toJoin;
		synchronized (mtx)
		{
			if (stopping)
				return;
			stopping = true;
			toJoin = workers;
			workers = null;
			cond.notifyAll();
		}
		foreach (t; toJoin)
		{
			if (t is null)
				continue;
			try
				t.join(false);
			catch (Throwable)
			{
			}
		}
	}
}

unittest // WorkerPool executes all submitted tasks without spawning per-task OS threads
{
	import core.atomic : atomicLoad, atomicOp;
	import core.time : msecs;

	shared int doneCount;
	auto pool = new WorkerPool(4);
	foreach (_; 0 .. 40)
		pool.submit(() { atomicOp!"+="(doneCount, 1); });
	foreach (_; 0 .. 200)
	{
		if (atomicLoad(doneCount) == 40)
			break;
		Thread.sleep(5.msecs);
	}
	pool.shutdown();
	assert(atomicLoad(doneCount) == 40);
}

version (Windows) version (unittest)
{
	import core.sys.windows.windef : BOOL, DWORD, HANDLE;
	private extern (Windows) nothrow @nogc BOOL GetProcessHandleCount(HANDLE hProcess, DWORD* pdwHandleCount);
}

unittest // spawnReapedDaemon + reapFinishedThreads closes Windows thread handles
{
	import core.atomic : atomicLoad, atomicOp;
	import core.time : msecs;

	reapFinishedThreads();
	// Warm up runtime/mutex allocations before snapshotting handles.
	shared int warmup;
	spawnReapedDaemon(() { atomicOp!"+="(warmup, 1); });
	foreach (_; 0 .. 100)
	{
		if (atomicLoad(warmup) == 1)
			break;
		Thread.sleep(5.msecs);
	}
	Thread.sleep(20.msecs);
	reapFinishedThreads();

	version (Windows)
	{
		import core.sys.windows.windef : DWORD;
		import core.sys.windows.winbase : GetCurrentProcess;

		DWORD before = 0;
		assert(GetProcessHandleCount(GetCurrentProcess(), &before) != 0);
	}

	shared int finished;
	foreach (_; 0 .. 40)
		spawnReapedDaemon(() { atomicOp!"+="(finished, 1); });
	foreach (_; 0 .. 400)
	{
		if (atomicLoad(finished) == 40)
			break;
		Thread.sleep(5.msecs);
	}
	assert(atomicLoad(finished) == 40);
	Thread.sleep(30.msecs);
	reapFinishedThreads();

	version (Windows)
	{
		DWORD after = 0;
		assert(GetProcessHandleCount(GetCurrentProcess(), &after) != 0);
		assert(after <= before + 16, "thread handles leaked across spawnReapedDaemon + reapFinishedThreads");
	}
}
