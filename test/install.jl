using Test
import IJulia
import IJulia: JSONX

@testset "installkernel" begin
    let kspec = IJulia.installkernel("ijuliatest", "-O3", "-p2",
                                     env=Dict("FOO"=>"yes"), specname="Yef1rLr4kXKxq9rbEh3m")
        try
            @test basename(kspec) == "Yef1rLr4kXKxq9rbEh3m"  # should not contain Julia version suffix
            @test dirname(kspec) == IJulia.kerneldir()
            @test isfile(joinpath(kspec, "kernel.json"))
            @test isfile(joinpath(kspec, "logo-32x32.png"))
            @test isfile(joinpath(kspec, "logo-64x64.png"))
            let k = JSONX.parsefile(joinpath(kspec, "kernel.json"))
                debugdesc = ccall(:jl_is_debugbuild,Cint,())==1 ? "-debug" : ""
                @test k["display_name"] == "ijuliatest $(VERSION.major).$(VERSION.minor)$(debugdesc)"
                @test k["argv"][end] == "{connection_file}"
                @test k["argv"][end-4:end-3] == ["-O3", "-p2"]
                @test count(startswith("--color"), k["argv"]) == 1
                @test "--color=yes" in k["argv"]
                @test k["language"] == "julia"
                @test k["env"]["FOO"] == "yes"
            end
        finally
            rm(kspec, force=true, recursive=true)
        end
    end

    let kspec = IJulia.installkernel("ahzAHZ019.-_ ~!@#%^&*()"; displayname="foo")
        try
            @test occursin("ahzahz019.-_-__________", basename(kspec))

            let k = JSONX.parsefile(joinpath(kspec, "kernel.json"))
                @test k["display_name"] == "foo"
            end
        finally
            rm(kspec, force=true, recursive=true)
        end
    end

    for color_args in (("--color=auto",), ("--color", "no"))
        let kspec = IJulia.installkernel("ijuliatest", "-O3", color_args...;
                                         specname="Yef1rLr4kXKxq9rbEh3m-color")
            try
                k = JSONX.parsefile(joinpath(kspec, "kernel.json"))
                @test count(startswith("--color"), k["argv"]) == 1
                @test k["argv"][end-3-length(color_args):end-3] == ["-O3", color_args...]
            finally
                rm(kspec, force=true, recursive=true)
            end
        end
    end

    # Smoke test the default Julia binary path
    julia_exe = IJulia.exe("julia")
    @test IJulia.julia_cmd("bin") == `$(joinpath("bin", julia_exe))`
end
