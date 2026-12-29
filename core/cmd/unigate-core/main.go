// Command unigate-core is the desktop entrypoint: a CLI for testing the
// core (parse/fetch/build/probe) and, with -tags "unigate_cshared
// unigate_desktop", a c-shared library exposing the mobile API over FFI.
package main

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"time"

	"github.com/Mrzinex/UniGate/core/bridge"
	"github.com/Mrzinex/UniGate/core/configbuilder"
	"github.com/Mrzinex/UniGate/core/mobile"
	"github.com/Mrzinex/UniGate/core/parser"
)

const version = bridge.Version

func main() {
	if len(os.Args) < 2 {
		usage()
		os.Exit(2)
	}
	var err error
	switch os.Args[1] {
	case "version":
		fmt.Println("unigate-core", version)
	case "parse":
		err = cmdParse(os.Args[2:])
	case "fetch":
		err = cmdFetch(os.Args[2:])
	case "build":
		err = cmdBuild(os.Args[2:])
	case "probe":
		err = cmdProbe(os.Args[2:])
	case "status":
		fmt.Println(mobile.StatusJSON())
	default:
		usage()
		os.Exit(2)
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, "error:", err)
		os.Exit(1)
	}
}

func usage() {
	fmt.Fprintln(os.Stderr, `usage: unigate-core <command> [args]
  version                 print version
  parse <uri-or-text>     auto-detect and parse an import, print JSON
  fetch <subscription-url> fetch and parse a subscription, print JSON
  build <settings.json>   compile settings file to sing-box config JSON
  probe <uri> [uri...]    TCP-ping nodes, print JSON
  status                  print core status JSON`)
}

func printJSON(v any) error {
	raw, err := json.MarshalIndent(v, "", "  ")
	if err != nil {
		return err
	}
	fmt.Println(string(raw))
	return nil
}

func cmdParse(args []string) error {
	if len(args) < 1 {
		return fmt.Errorf("parse requires an argument")
	}
	res, err := parser.Parse(args[0])
	if err != nil {
		return err
	}
	return printJSON(res)
}

func cmdFetch(args []string) error {
	if len(args) < 1 {
		return fmt.Errorf("fetch requires a subscription URL")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 45*time.Second)
	defer cancel()
	res, err := parser.FetchSubscription(ctx, args[0], nil)
	if err != nil {
		return err
	}
	return printJSON(res)
}

func cmdBuild(args []string) error {
	if len(args) < 1 {
		return fmt.Errorf("build requires a settings JSON file")
	}
	data, err := os.ReadFile(args[0])
	if err != nil {
		return err
	}
	var settings configbuilder.Settings
	if err := json.Unmarshal(data, &settings); err != nil {
		return fmt.Errorf("decoding settings: %w", err)
	}
	res, err := configbuilder.Build(settings)
	if err != nil {
		return err
	}
	return printJSON(res)
}

func cmdProbe(args []string) error {
	if len(args) < 1 {
		return fmt.Errorf("probe requires at least one URI")
	}
	var nodes []parser.Node
	for _, arg := range args {
		node, err := parser.ParseURI(arg)
		if err != nil {
			return err
		}
		nodes = append(nodes, node)
	}
	core := bridge.New(nil)
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	res, err := core.Probe(ctx, bridge.ProbeTCP, nodes)
	if err != nil {
		return err
	}
	return printJSON(res)
}
