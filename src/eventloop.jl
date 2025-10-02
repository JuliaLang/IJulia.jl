"""
    eventloop(socket, kernel, msgs, handlers)

Generic event loop for one of the [kernel
sockets](https://jupyter-client.readthedocs.io/en/latest/messaging.html#introduction).
"""
function eventloop(socket, kernel, msgs, handlers)
    while isopen(msgs)
        try
            while isopen(msgs)
                msg = take!(msgs) # can throw if `msgs` is closed while waiting on it
                try
                    send_status("busy", kernel, msg)
                    msg_type = msg.header["msg_type"]::String
                    invokelatest(get(handlers, msg_type, unknown_request), socket, kernel, msg)
                catch e
                    if e isa InterruptException && kernel.shutting_down[]
                        # If we're shutting down, just return immediately
                        return
                    elseif !isa(e, InterruptException)
                        # Try to keep going if we get an exception, but
                        # send the exception traceback to the front-ends.
                        # (Ignore SIGINT since this may just be a user-requested
                        # kernel interruption to interrupt long calculations.)
                        #
                        # Reporting the exception must never throw, otherwise
                        # it would escape and kill this task, after which the
                        # kernel would silently stop responding to requests.
                        bt = catch_backtrace()
                        try
                            content = error_content(e, bt; msg="KERNEL EXCEPTION")
                            map(s -> println(orig_stderr[], s), content["traceback"])
                            send_ipython(kernel.publish[], kernel, msg_pub(kernel.execute_msg, "error", content))
                        catch report_ex
                            report_bt = catch_backtrace()

                            try
                                println(orig_stderr[], "KERNEL EXCEPTION:")
                                showerror(orig_stderr[], e, bt)
                                println(orig_stderr[], "\n\nCaused this exception while reporting it to the front-ends:")
                                showerror(orig_stderr[], report_ex, report_bt)
                                println(orig_stderr[])
                            catch
                            end

                            # Try sending a minimal error message that doesn't
                            # depend on any of the display machinery.
                            try
                                evalue = "Failed to report a kernel exception, see the kernel logs for details."
                                content = Dict("ename" => string(typeof(e)),
                                               "evalue" => evalue,
                                               "traceback" => [string(typeof(e)), evalue])
                                send_ipython(kernel.publish[], kernel, msg_pub(kernel.execute_msg, "error", content))
                            catch
                            end
                        end
                    end
                finally
                    flush_all()
                    send_status("idle", kernel, msg)
                end
                yield()
            end
        catch e
            if kernel.shutting_down[] || isa(e, ZMQ.StateError) || isa(e, InvalidStateException)
                # a ZMQ.StateError is almost certainly because of a closed socket
                # an InvalidStateException is because of a closed channel
                return
            elseif !isa(e, InterruptException)
                # the Jupyter manager may send us a SIGINT if the user
                # chooses to interrupt the kernel; don't crash for that
                rethrow()
            end
        end
        yield()
    end
end

"""
    waitloop(kernel)

Main loop of a kernel. Runs the event loops for the control, shell, and iopub sockets
(note: in IJulia the shell socket is called `requests`).
"""
function waitloop(kernel)
    control_msgs = Channel{Msg}(32) do ch
        task_local_storage(:IJulia_task, "control msgs receive task")
        while isopen(kernel.control[])
            try
                msg::Msg = recv_ipython(kernel.control[], kernel)
                put!(ch, msg)
            catch e
                if kernel.shutting_down[] || isa(e, EOFError)
                    # an EOFError is because of a closed socket
                    return
                else
                    rethrow()
                end
            end
            yield()
        end
    end

    iopub_msgs = Channel{Msg}(32)
    request_msgs = Channel{Msg}(32) do ch
        task_local_storage(:IJulia_task, "request msgs receive task")
        while isopen(kernel.requests[])
            try
                msg::Msg = recv_ipython(kernel.requests[], kernel)
                if haskey(iopub_handlers, msg.header["msg_type"])
                    put!(iopub_msgs, msg)
                else
                    put!(ch, msg)
                end
            catch e
                if kernel.shutting_down[] || isa(e, EOFError)
                    close(iopub_msgs) # otherwise iopubs_msg would remain open, but with no producer anymore
                    # an EOFError is because of a closed socket
                    return
                else
                    rethrow()
                end
            end
            yield()
        end
    end

    # tasks must all be on the same thread as the `waitloop` calling thread, because
    # `throwto` can't cross/change threads
    control_task = @async begin
        task_local_storage(:IJulia_task, "control handle/write task")
        eventloop(kernel.control[], kernel, control_msgs, handlers)
    end
    kernel.requests_task[] = @async begin
        task_local_storage(:IJulia_task, "requests handle/write task")
        eventloop(kernel.requests[], kernel, request_msgs, handlers)
    end
    kernel.iopub_task[] = @async begin
        task_local_storage(:IJulia_task, "iopub handle/write task")
        eventloop(kernel.requests[], kernel, iopub_msgs, iopub_handlers)
    end

    # msg channels should close when tasks are terminated
    bind(control_msgs, control_task)
    bind(request_msgs, kernel.requests_task[])
    # unhandled errors in iopub_task should also kill the request_msgs channel (since we
    # currently don't restart a failed iopub task)
    bind(request_msgs, kernel.iopub_task[])
    bind(iopub_msgs, kernel.iopub_task[])

    while kernel.inited
        try
            wait(kernel.stop_event)
        catch e
            # send interrupts (user SIGINT) to the code-execution task
            if isa(e, InterruptException)
                @async Base.throwto(kernel.requests_task[], e)
                @async Base.throwto(kernel.iopub_task[], e)
            else
                rethrow()
            end
        else
            # only wait for tasks to finish for a non-error'ed try wait
            wait(control_task)
            wait(kernel.requests_task[])
            wait(kernel.iopub_task[])
        end
    end
end
